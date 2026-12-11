// tb_p10_parent.v - independent DV testbench for the reduced conv parent
// eits_p10_conv_parent (VM-11 conv_parent part, VC-02b second TB, CR-P0-05 (a)(b)).
//
// Written from RTL Plan 3.12.4 / Spec D.12 / INTEGRATION_ADDENDUM and from the
// consumer contract of eits_conv_tile_controller.  Of the DUT only the header
// comment and port list (lines 1-72 of eits_p10_conv_parent.v) were read; its body,
// its author testbench and mutant tool were not.  The canonical
// eits_conv_parent_adapter is instantiated as a black box next to the DUT and
// driven with the same commands (only its fault-code block was read, to decode
// obs_current_code while debugging the driver).  Three-way comparison per command:
//   DUT stream == Python reference (p10_parent_ref.py), record by record
//   CAN stream == Python reference,                     record by record
//   DUT stream == CAN stream  (record count + 64-bit stream hash, per command)
//
// Plusargs
//   +REFDIR=<dir>   output of p10_parent_ref.py gen (setN.{cmd,proof,meta,exp}.hex)
//   +NSETS=<n>      number of sets in REFDIR (default 1)
//   +SETSEL=<hex>   bit mask of the sets to run (default all)
//   +SEED=<n>       stall-generator seed (default 1)
//   +MUT=<n>        TB self-test: corrupt the DUT outputs (0 = off, see "mutations")
//   +MAXITEM=<n>    run only the first n items of every set (0 = all)
//   +V=1            per-item trace
//   +WDOG=<cycles>  global watchdog (default 60000000)
//
// Each side (DUT, canonical) has its own driver, child emulator (stand-in for
// eits_conv_tile_controller: cmd / plan / done handshake with the plan
// acceptance rules of the real controller) and protocol monitor.  The two sides
// get different random stall streams.
//
// Requirement map of the checks
//   CR-P0-05 (a) complete DENSE plan stream + S1 flag ........ ids 3 6 7 20 22 (Plan 3.12.4 formulas, Spec D.12)
//   CR-P0-05 (b) reduced parent vs canonical on all records .. id 21 (+ every id on the canonical side)
//   consumer contract of eits_conv_tile_controller ........... ids 4 5 9 (W5, W3/W4, W2/W6)
//   handshake setup/proof -> cmd -> plan -> done -> release .. ids 1 2 8 10 11 12 13 14 17 (Plan 3.12.4, F9)
//   fault / reset (INTERFACE 5.1, Plan F9) ................... ids 18 23 24 25 26 27 32
//   protocol robustness of the reduced parent (documented) ... ids 28 29 30 31
//
// Ids 14, 15, 16 (and the stay-high part of 9) are equivalence checks against the observed
// canonical timeline of command_accepted / conv_plan_certified / conv_cmd_registry_valid; the Spec only
// fixes the consumer-visible part (ids 4, 5, 9 first half).  All other ids are Spec / Plan / INTERFACE rules.
//
// Check ids (the coverage lines count how often each id was evaluated)
//   0 XOUT         control outputs never X/Z while a command is in flight
//   1 CMD_STAB     conv_cmd_valid / conv_cmd_record held until conv_cmd_ready
//   2 PLAN_STAB    conv_plan_valid / conv_plan_record held until conv_plan_ready
//   3 PLAN_WIN     plan_valid only while the child holds the command, DENSE, stream not exhausted
//   4 CERT         plan_valid -> conv_plan_certified (consumer W5)
//   5 CONSUMER     every plan record passes the consumer rules (plan_owner_bad / W3)
//   6 REC_EXP      every plan record equals the Python reference record
//   7 COUNT        number of plan records == pixels*K (DENSE) / 0 (DW, STEM, OCR)
//   8 CMD_REC      command record handed to the child == setup_command of the item
//   9 REGVALID     conv_cmd_registry_valid high at command accept and while the child holds it (W2/W6);
//                  once seen high in a command it stays high until the release handshake (canonical timeline)
//  10 REL_EARLY    release_ready never before conv_done_valid
//  11 REL_HOLD     release_ready held until release_valid (RET holds)
//  12 SETUP_BUSY   setup_ready low from setup accept to release (RTL Plan F9)
//  13 SETUP_IDLE   setup_ready high in IDLE (reduced parent, INTERFACE 5.1)
//  14 ACC_WIN      command_accepted high exactly from the cycle after command accept to release
//  15 CERT_EQ      conv_plan_certified == conv_plan_valid
//  16 REG_IDLE     conv_cmd_registry_valid low when idle
//  17 POST         idle outputs low between commands (plan_valid, release_ready, cmd_valid)
//  18 FAULT_LEGAL  reduced parent `fault` quiet in the legal protocol
//  19 ITEM_DONE    command completes inside the watchdog budget
//  20 LAST_DROP    conv_plan_valid low in the cycle after the last record
//  21 THREEWAY     DUT vs canonical per command: record count + stream hash
//  22 EXPCNT       stimulus sanity: Python count == pixels*K from the command fields
//  23 RST_IDLE     outputs idle after a reset (injected in each phase)
//  24 RST_RERUN    the command completes correctly after a reset in each phase
//  25 FAULT_SET    setup_valid without proof_valid raises `fault` (reduced parent)
//  26 FAULT_STICKY fault stays set until reset
//  27 FAULT_CLR    fault cleared by reset
//  28 PULSE        one-cycle setup+proof pulse is latched, later input changes are ignored
//  29 HOLD_RUNS    setup held high through the command: exactly two accepts, none while busy
//  30 EARLYREL     release_valid asserted early cannot complete the release early
//  31 DONE_HOLD    done held (done_ready low) does not break the command
//  32 CAN_CLEAN    the canonical adapter raises no W/O fault in the legal flows
//  33 SET_COUNT    items run == items selected
// Scenario SCN_READYHIGH (12): conv_plan_ready stuck high in every phase (ready before valid, ready without valid)
// Scenario SCN_SPURIOUS (13, reduced parent only): stray conv_done_valid pulse, release_valid for 3 cycles and
//   proof_valid alone in IDLE, then a normal command: it must run exactly as without the strays
// Scenario SCN_RELEARLY (14, reduced parent only, INFORMATIONAL PROBE, never counted as an error): done is held
//   (done_ready low, as the canonical parent would wait for) while release_valid is offered as soon as release_ready
//   is high; prints NOTE lines on whether the release completed before the child's done acknowledge and whether
//   conv_cmd_registry_valid fell while the child still held the command (consumer W6)
// Scenario SCN_FORMULA (15, reduced parent only, INFORMATIONAL PROBE, never counted as an error): DENSE commands
//   with plane_words / last_k_mask outside what a legal tile can produce (the canonical parent rejects them), to
//   exercise the plan-record depth fields (word[11:10]), the high word-pointer bits and the 'a'-half gating
//   (tail[7:0]==0) against the Plan 3.12.4 formulas; prints a NOTE with the number of differing records
//
// Mutations (+MUT=n, DUT outputs only; the verdict must be FAIL for n = 1..17)
//   1 row_a bit0 flipped when index[3:0]==5      2 s1 flag forced 0
//   3 tail forced 0xFFFF                          4 selector bit0 flipped when index[2:0]==7
//   5 plan_valid withdrawn while stalled (idx%4==1) 6 plan_certified low at index 3
//   7 setup_ready high in RET (F9)                8 command record bit 7 flipped
//   9 registry_valid low in RET                  10 one extra plan record after the last
//  11 last record skipped                        12 release_ready early (child in DRAIN)
//  13 fault output stuck 0                       14 command_accepted one cycle too long
//  15 plan_valid raised together with cmd_valid  16 release_ready one cycle too long after release
//  17 setup_ready low in IDLE (unless setup_valid is offered)
`timescale 1ns/1ps

`define ID_XOUT        0
`define ID_CMD_STAB    1
`define ID_PLAN_STAB   2
`define ID_PLAN_WIN    3
`define ID_CERT        4
`define ID_CONSUMER    5
`define ID_REC_EXP     6
`define ID_COUNT       7
`define ID_CMD_REC     8
`define ID_REGVALID    9
`define ID_REL_EARLY   10
`define ID_REL_HOLD    11
`define ID_SETUP_BUSY  12
`define ID_SETUP_IDLE  13
`define ID_ACC_WIN     14
`define ID_CERT_EQ     15
`define ID_REG_IDLE    16
`define ID_POST        17
`define ID_FAULT_LEGAL 18
`define ID_ITEM_DONE   19
`define ID_LAST_DROP   20
`define ID_THREEWAY    21
`define ID_EXPCNT      22
`define ID_RST_IDLE    23
`define ID_RST_RERUN   24
`define ID_FAULT_SET   25
`define ID_FAULT_STICKY 26
`define ID_FAULT_CLR   27
`define ID_PULSE       28
`define ID_HOLD_RUNS   29
`define ID_EARLYREL    30
`define ID_DONE_HOLD   31
`define ID_CAN_CLEAN   32
`define ID_SET_COUNT   33
`define NIDS           34

// scenario codes (p10_parent_ref.py SCN_*)
`define SCN_NORMAL     0
`define SCN_PULSE      1
`define SCN_HOLD       2
`define SCN_EARLYREL   3
`define SCN_RST_CMD    4
`define SCN_RST_PLAN   5
`define SCN_RST_DONE   6
`define SCN_RST_RET    7
`define SCN_FAULT      8
`define SCN_DONESTALL  9
`define SCN_FASTDONE   10
`define SCN_LONGSTALL  11
`define SCN_READYHIGH  12
`define SCN_SPURIOUS   13
`define SCN_RELEARLY   14
`define SCN_FORMULA    15

// ============================================================================
// One side: parent under test + child emulator + driver + monitors
// ============================================================================
module p10par_side #(
    parameter IS_CAN = 0,
    parameter [31:0] SEED = 32'h1
) (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        go,
    input  wire [15:0] first,
    input  wire [15:0] last,
    output reg         done,
    output reg [31:0]  checks,
    output reg [31:0]  errors
);
    localparam [23:0] SIDE = IS_CAN ? "CAN" : "DUT";
    localparam [2:0] C_IDLE = 3'd0, C_WAIT = 3'd1, C_RUN = 3'd2, C_DRAIN = 3'd3, C_DONE = 3'd4;
    localparam [3:0] ST_OFF = 4'd0, ST_PICK = 4'd1, ST_GAP = 4'd2, ST_SETUP = 4'd3, ST_ACT = 4'd4,
                     ST_POST = 4'd5, ST_RSTINJ = 4'd6, ST_RSTWAIT = 4'd7, ST_FPROBE = 4'd8, ST_STRAY = 4'd9;

    // ------------------------------------------------------------------ declarations
    integer cov_n [0:63];
    integer err_n [0:63];
    integer note_n [0:63];
    integer probe_items, probe_early_rel, probe_regdrop, probe_form_items, probe_form_rec, probe_form_bad;
    integer n_items, n_records, n_runs, n_resets;
    integer prof_use [0:15];
    integer cls_use [0:15];
    integer scn_use [0:15];
    integer ii;
    integer verbose;
    integer maxitem;
    integer mut;
    integer trc0, trc1;

    // driver outputs towards the parent
    reg           setup_valid, proof_valid, release_valid;
    reg  [3311:0] cur_cmd;
    reg  [2548:0] cur_proof;
    reg           inj_rst;
    wire          rst_loc_n = rst_n & ~inj_rst;

    // parent outputs (raw)
    wire          p_setup_ready, p_cmd_valid, p_reg_valid, p_plan_valid, p_plan_cert;
    wire          p_release_ready, p_cmd_acc, p_fault;
    wire [7:0]    p_code;
    wire [3311:0] p_cmd_rec;
    wire [284:0]  p_plan_rec;

    // child emulator state
    reg  [2:0]    c_st;
    reg  [3311:0] c_cmd_q;
    reg  [15:0]   c_cnt;
    reg  [15:0]   c_dly;
    reg           g_cmd, g_plan, g_done;
    reg           outdone;
    reg           mut_extra;
    reg           ready_all;
    reg           stray_done;
    reg           busy, holding, accw, accw_prev, rh_q;

    wire [334:0]  c_desc   = c_cmd_q[2555:2221];
    wire [7:0]    c_tp     = c_desc[223:216];
    wire [6:0]    c_kb     = c_cmd_q[1746:1740];
    wire [15:0]   c_inlim  = {8'd0, c_tp} * {9'd0, c_kb};
    wire          c_dense_w = (c_cmd_q[1861:1860] == 2'd0);
    wire [15:0]   c_chan   = c_desc[87:72];
    wire [15:0]   c_cbase  = c_desc[103:88];
    wire [15:0]   c_livech = c_chan - c_cbase;
    wire [4:0]    c_livecnt = (c_livech >= 16'd12) ? 5'd12 : c_livech[4:0];
    wire          c_quant  = (c_desc[226:225] == 2'd0);
    wire [12:0]   c_useful = ({5'd0, c_tp} * {8'd0, c_livecnt}) << (c_quant ? 2'd0 : 2'd2);
    wire [148:0]  c_done_rec = {c_useful, c_tp, c_inlim, c_inlim, c_cmd_q[95:64], c_cmd_q[63:0]};

    // ---- mutated view of the DUT outputs (TB self-test); identical to p_* when MUT==0
    wire          mutating = (IS_CAN == 0) && (mut != 0);
    wire [15:0]   p_index  = p_plan_rec[239:224];
    wire          plan_ready_w = ready_all ? 1'b1 : ((c_st == C_RUN) && c_dense_w && g_plan);
    wire          mut_drop_valid = mutating && (mut == 5) && (p_index[1:0] == 2'd1) && !plan_ready_w;
    wire          mut_skip_last  = mutating && (mut == 11) && (p_index == c_inlim - 16'd1) && c_dense_w;
    wire          m_plan_valid = (p_plan_valid & ~mut_drop_valid & ~mut_skip_last) | (mutating && mut == 10 && mut_extra)
                                 | (mutating && mut == 15 && p_cmd_valid);
    wire [284:0]  m_plan_rec =
        p_plan_rec
        ^ ((mutating && mut == 1 && p_index[3:0] == 4'd5) ? (285'd1 << 244) : 285'd0)
        ^ ((mutating && mut == 2 && p_plan_rec[268]) ? (285'd1 << 268) : 285'd0)
        ^ ((mutating && mut == 3) ? ({269'd0, (p_plan_rec[284:269] ^ 16'hFFFF)} << 269) : 285'd0)
        ^ ((mutating && mut == 4 && p_index[2:0] == 3'd7) ? (285'd1 << 264) : 285'd0);
    wire          m_plan_cert   = p_plan_cert & ~(mutating && mut == 6 && p_index == 16'd3);
    wire          m_setup_ready = (p_setup_ready & ~(mutating && mut == 17 && !busy && !setup_valid))
                                 | (mutating && mut == 7 && p_release_ready);
    wire [3311:0] m_cmd_rec     = p_cmd_rec ^ ((mutating && mut == 8) ? 3312'd128 : 3312'd0);
    wire          m_reg_valid   = p_reg_valid & ~(mutating && mut == 9 && p_release_ready);
    wire          m_release_ready = p_release_ready | (mutating && mut == 12 && c_st == C_DRAIN)
                                 | (mutating && mut == 16 && rh_q);
    wire          m_fault       = p_fault & ~(mutating && mut == 13);
    wire          m_cmd_acc     = p_cmd_acc | (mutating && mut == 14 && !busy && accw_prev);

    // child outputs
    wire cmd_ready_w  = (c_st == C_IDLE) && m_reg_valid && g_cmd;
    wire done_valid_w = (c_st == C_DONE) | stray_done;
    wire done_ready_w = g_done;

    // driver / monitor state (a single clocked process owns everything below)
    reg [3:0]    st;
    reg [31:0]   rng;
    reg          rng_tog;
    integer      ci, last_i, setno;
    integer      n_exp, ebase_i;
    reg [3311:0] item_cmd;
    reg [2548:0] item_proof;
    reg [63:0]   meta;
    reg [7:0]    fl, scn, scn0;
    integer      accepts, hold_target;
    integer      acc_n;
    reg [63:0]   hash;
    reg [63:0]   viol_mask;
    integer      wd, wd_max;
    integer      gap_cnt, rel_wait, post_cnt, inj_cnt, rstw, fp, fp_cnt, fp_len;
    integer      idle_cnt, stall_cmd_cnt, stall_plan_cnt, ret_cnt, done_cnt;
    integer      trig_n;
    reg          done_seen, dseen, rel_issued, rv_seen;
    reg          item_active, post_rst, after_rst_rerun, do_inject, bad_item;
    reg          fault_ok;
    reg          prev_cv, prev_cr, prev_plv, prev_plr, prev_rr, prev_relv, prev_last_acc;
    reg [3311:0] prev_crec;
    reg [284:0]  prev_prec;
    reg          fault_seen_fp;
    reg          can_fault_flag;
    reg          probe_mode, rel_early_done;
    integer      sp;
    integer      pp, cp, dp;
    integer      pg_a, pg_b, pg_c, pg_ph, cg_c, dg_c;
    integer      wait_dly_cfg, drain_cfg, nd_cfg;
    integer      fast_d;
    reg [284:0]  exp_rec;
    reg [15:0]   plan_tail_exp;
    reg          cons_ok;
    reg          sa_edge, ca_edge, pa_edge, da_edge, rh_edge;
    reg [31:0]   rnd32;
    integer      acc_next;

    initial begin
        for (ii = 0; ii < 64; ii = ii + 1) begin cov_n[ii] = 0; err_n[ii] = 0; note_n[ii] = 0; end
        probe_items = 0; probe_early_rel = 0; probe_regdrop = 0; probe_form_items = 0; probe_form_rec = 0; probe_form_bad = 0;
        for (ii = 0; ii < 16; ii = ii + 1) begin prof_use[ii] = 0; cls_use[ii] = 0; scn_use[ii] = 0; end
        n_items = 0; n_records = 0; n_runs = 0; n_resets = 0;
        checks = 0; errors = 0;
        if (!$value$plusargs("V=%d", verbose)) verbose = 0;
        if (!$value$plusargs("MAXITEM=%d", maxitem)) maxitem = 0;
        if (!$value$plusargs("MUT=%d", mut)) mut = 0;
        if (!$value$plusargs("TRC0=%d", trc0)) trc0 = 0;
        if (!$value$plusargs("TRC1=%d", trc1)) trc1 = -1;
    end

    // optional cycle trace of one side (+TRC0=<first cycle> +TRC1=<last cycle>)
    always @(posedge clk) begin
        if (rst_n && tb_p10_parent.cyc >= trc0 && tb_p10_parent.cyc <= trc1)
            $display("TRC %0s cyc=%0d st=%0d sv=%b pv=%b rv=%b | sr=%b cv=%b rg=%b plv=%b cert=%b rr=%b acc=%b F=%b code=%0d | c_st=%0d cr=%b pr=%b dv=%b dr=%b cnt=%0d acc_n=%0d busy=%b hold=%b",
                     SIDE, tb_p10_parent.cyc, st, setup_valid, proof_valid, release_valid, m_setup_ready, p_cmd_valid, m_reg_valid,
                     m_plan_valid, m_plan_cert, m_release_ready, m_cmd_acc, m_fault, p_code, c_st, cmd_ready_w, plan_ready_w,
                     done_valid_w, done_ready_w, c_cnt, acc_n, busy, holding);
    end

    // ------------------------------------------------------------------ parent instance
    generate
        if (IS_CAN) begin : g_can
            wire [135:0] pool_status = {{cur_cmd[1827:1764], cur_cmd[1827:1764]}, 8'hF3};
            wire [142:0] weight_bind = {cur_cmd[1639:1576], cur_cmd[1713:1704], 1'b1,
                                        cur_cmd[1703:1672], cur_cmd[1671:1640], 1'b1, 3'd3};
            wire [532:0] out_bind = {cur_cmd[2555:2221], cur_cmd[2220:2189], cur_cmd[2188:2157],
                                     cur_cmd[63:0], cur_cmd[2156:2093],
                                     outdone ? 4'd3 : 4'd2, 2'd2};
            wire obs_w, obs_o;
            eits_conv_parent_adapter u_par (
                .clk(clk), .rst_n(rst_loc_n), .guard_failed(1'b0), .guard_kill(1'b0),
                .setup_valid(setup_valid), .setup_command(cur_cmd),
                .proof_valid(proof_valid), .proof_record(cur_proof),
                .conv_cmd_ready(cmd_ready_w), .conv_candidate_cmd_ready(cmd_ready_w),
                .conv_retained_command(c_cmd_q),
                .conv_plan_ready(plan_ready_w), .conv_candidate_plan_ready(plan_ready_w),
                .conv_done_valid(done_valid_w), .conv_candidate_done_valid(done_valid_w),
                .conv_done_ready(done_ready_w), .conv_done_record(c_done_rec),
                .parent_source_status(pool_status), .parent_weight_bind(weight_bind),
                .parent_output_bind(out_bind), .parent_weight_read_reserved(1'b1),
                .parent_output_fill_reserved(1'b1), .parent_numeric_registry_verified(1'b1),
                .parent_numeric_quiescent(1'b1), .parent_hub_empty_raw(1'b1),
                .parent_weight_read_idle_raw(1'b1),
                .release_valid(release_valid), .release_record({6'h3f, 32'd0, cur_proof}),
                .setup_ready(p_setup_ready), .candidate_setup_ready(),
                .conv_cmd_valid(p_cmd_valid), .conv_cmd_record(p_cmd_rec),
                .conv_cmd_registry_valid(p_reg_valid), .conv_plan_valid(p_plan_valid),
                .conv_plan_record(p_plan_rec), .conv_plan_certified(p_plan_cert),
                .release_ready(p_release_ready), .candidate_release_ready(),
                .retained_publication_valid(), .command_accepted(p_cmd_acc),
                .retained_proof(), .adapter_phase(), .plan_exhausted(), .plan_index(),
                .obs_W(obs_w), .obs_O(obs_o), .obs_local_sticky(), .obs_current_code(p_code),
                .obs_record_origin(), .obs_record_available(), .obs_transaction_tag(),
                .obs_context_tag(), .obs_source_tag(), .obs_destination_tag(),
                .obs_lane_error(), .observed_command(), .observed_proof(),
                .observed_release(), .observed_parent_bindings(), .observed_done(),
                .observed_extension_available(), .observed_reference_bundle(),
                .observed_reference_available(), .observed_reference_valid());
            assign p_fault = obs_w | obs_o;
        end else begin : g_dut
            wire flt;
            eits_p10_conv_parent u_par (
                .clk(clk), .rst_n(rst_loc_n),
                .setup_valid(setup_valid), .setup_command(cur_cmd),
                .proof_valid(proof_valid), .proof_record(cur_proof),
                .conv_cmd_ready(cmd_ready_w), .conv_plan_ready(plan_ready_w),
                .conv_done_valid(done_valid_w), .release_valid(release_valid),
                .setup_ready(p_setup_ready), .conv_cmd_valid(p_cmd_valid),
                .conv_cmd_record(p_cmd_rec), .conv_cmd_registry_valid(p_reg_valid),
                .conv_plan_valid(p_plan_valid), .conv_plan_record(p_plan_rec),
                .conv_plan_certified(p_plan_cert), .release_ready(p_release_ready),
                .command_accepted(p_cmd_acc), .fault(flt));
            assign p_fault = flt;
            assign p_code = 8'd0;
        end
    endgenerate

    // ------------------------------------------------------------------ helpers
    function [63:0] fnv_rec;
        input [63:0]  h_in;
        input [284:0] rec;
        reg   [287:0] r;
        reg   [63:0]  h;
        integer       j;
        begin
            r = {3'b000, rec};
            h = h_in;
            for (j = 0; j < 9; j = j + 1)
                h = (h ^ {32'h0, r[32*j +: 32]}) * 64'h0000_0100_0000_01b3;
            fnv_rec = h;
        end
    endfunction

    task viol;   // a rule was violated in this cycle (informational probes only print a NOTE)
        input integer id;
        begin
            if (probe_mode) begin
                note_n[id] = note_n[id] + 1;
                if (note_n[id] <= 2)
                    $display("TB_P10_PARENT: NOTE (probe) side=%0s id=%0d set=%0d item=%0d cyc=%0d scn=%0d",
                             SIDE, id, setno, ci, tb_p10_parent.cyc, scn);
                if (id == `ID_REGVALID) probe_regdrop = probe_regdrop + 1;
                if (scn == `SCN_FORMULA && (id == `ID_REC_EXP || id == `ID_CONSUMER)) probe_form_bad = probe_form_bad + 1;
            end else begin
                checks = checks + 1;
                cov_n[id] = cov_n[id] + 1;
                errors = errors + 1;
                err_n[id] = err_n[id] + 1;
                viol_mask[id] = 1'b1;
                if (err_n[id] <= 3 && errors <= 80)
                    $display("TB_P10_PARENT: ERROR side=%0s id=%0d set=%0d item=%0d cyc=%0d scn=%0d acc_n=%0d/%0d",
                             SIDE, id, setno, ci, tb_p10_parent.cyc, scn, acc_n, n_exp);
            end
        end
    endtask

    task okc;    // a check held
        input integer id;
        begin
            checks = checks + 1;
            cov_n[id] = cov_n[id] + 1;
        end
    endtask

    task rule;   // end-of-command rule: pass when no violation was recorded for it
        input integer id;
        begin
            if (!viol_mask[id]) okc(id);
        end
    endtask

    task pick_profiles;
        begin
            rnd32 = rng;
            pp = rnd32[2:0];
            cp = rnd32[5:4];
            dp = rnd32[9:8];
            if (cp == 1) cp = 0;
            if (dp == 1 || dp == 2) dp = 0;
            pg_a = 4 + (rnd32[20:16] % 29);
            pg_b = 0;
            pg_c = 100 + (rnd32[28:20] % 300);
            pg_ph = 0;
            cg_c = 20 + (rnd32[27:19] % 280);
            dg_c = 20 + (rnd32[26:21] % 40);
            wait_dly_cfg = (rnd32[14:10] % 18);
            drain_cfg = 3 + (rnd32[18:14] % 28);
            nd_cfg = 8 + (rnd32[23:18] % 40);
            fast_d = 0;
            case (scn)
                `SCN_READYHIGH: begin pp = 0; cp = 0; dp = 0; wait_dly_cfg = 0; end
                `SCN_SPURIOUS: begin pp = rnd32[1:0] + 1; cp = 0; dp = 0; end
                `SCN_FORMULA: begin pp = rnd32[1:0]; cp = 0; dp = 0; end
                `SCN_RELEARLY: begin pp = rnd32[1:0] + 1; cp = 0; dp = 2; dg_c = 40; end
                `SCN_LONGSTALL: begin
                    pp = 9; cp = 2; pg_c = 450; cg_c = 300; pg_a = (n_exp / 2) + 1; pg_b = 350;
                end
                `SCN_DONESTALL: begin pp = 1; cp = 0; dp = 2; dg_c = 25 + (rnd32[23:20] % 30); end
                `SCN_FASTDONE: begin
                    pp = 0; cp = 0; dp = 0; wait_dly_cfg = 1 + (rnd32[12:11] % 3);
                    fast_d = rnd32[17:16] % 4; nd_cfg = 4;
                end
                `SCN_RST_CMD: begin pp = 0; cp = 2; cg_c = 100000; end
                `SCN_RST_PLAN: begin
                    pp = 8; cp = 0;
                    trig_n = (n_exp >= 2) ? (n_exp / 2) : 0;
                    pg_a = trig_n;
                end
                `SCN_RST_DONE: begin pp = 0; cp = 0; dp = 2; dg_c = 100000; end
                `SCN_RST_RET: begin pp = 1; cp = 0; dp = 0; end
                `SCN_PULSE, `SCN_HOLD, `SCN_EARLYREL, `SCN_FAULT: begin pp = rnd32[1:0] + 1; cp = 0; dp = 0; end
                default: begin end
            endcase
            prof_use[pp] = prof_use[pp] + 1;
        end
    endtask

    task rerun_profiles;   // new stall profile for the re-run after an injected reset
        begin
            rnd32 = rng;
            pp = rnd32[1:0]; cp = 0; dp = 0; pg_a = 4 + (rnd32[20:16] % 29); pg_b = 0; pg_c = 60 + (rnd32[27:20] % 60);
            pg_ph = 0; wait_dly_cfg = (rnd32[14:10] % 18); drain_cfg = 3 + (rnd32[18:14] % 28);
            nd_cfg = 8 + (rnd32[23:18] % 40); fast_d = 0;
        end
    endtask

    task start_run;   // a new command run starts (setup accepted)
        begin
            acc_n = 0; hash = 64'hcbf2_9ce4_8422_2325; viol_mask = 64'd0;
            wd = 0; done_seen = 1'b0; dseen = 1'b0; rel_issued = 1'b0; rv_seen = 1'b0;
            stall_cmd_cnt = 0; stall_plan_cnt = 0; ret_cnt = 0; done_cnt = 0;
        end
    endtask

    task finish_item;   // end of one command run: count, per-run rules, results, next state
        begin
            if (acc_n == n_exp) okc(`ID_COUNT); else begin
                viol(`ID_COUNT);
                $display("   count mismatch side=%0s item=%0d got=%0d exp=%0d", SIDE, ci, acc_n, n_exp);
            end
            rule(`ID_XOUT); rule(`ID_CMD_STAB); rule(`ID_PLAN_STAB); rule(`ID_PLAN_WIN);
            rule(`ID_CERT); rule(`ID_REGVALID); rule(`ID_REL_EARLY); rule(`ID_REL_HOLD);
            rule(`ID_SETUP_BUSY); rule(`ID_ACC_WIN); rule(`ID_CERT_EQ); rule(`ID_REG_IDLE);
            if (item_cmd[1861:1860] == 2'd0) rule(`ID_LAST_DROP);
            if (!IS_CAN) begin rule(`ID_SETUP_IDLE); rule(`ID_FAULT_LEGAL); end
            else rule(`ID_CAN_CLEAN);
            if (scn == `SCN_DONESTALL) rule(`ID_DONE_HOLD);
            if (scn == `SCN_EARLYREL) rule(`ID_EARLYREL);
            if (scn == `SCN_PULSE) rule(`ID_PULSE);
            if (after_rst_rerun) okc(`ID_RST_RERUN);
            if (probe_mode && scn == `SCN_RELEARLY) probe_items = probe_items + 1;
            if (probe_mode && scn == `SCN_FORMULA) probe_form_items = probe_form_items + 1;
            if (IS_CAN) begin
                tb_p10_parent.res_cnt_c[ci] = acc_n; tb_p10_parent.res_hash_c[ci] = hash;
                tb_p10_parent.res_ok_c[ci] = (viol_mask == 64'd0);
            end else begin
                tb_p10_parent.res_cnt_d[ci] = acc_n; tb_p10_parent.res_hash_d[ci] = hash;
                tb_p10_parent.res_ok_d[ci] = (viol_mask == 64'd0);
            end
            if (scn == `SCN_HOLD && accepts < hold_target) begin
                st <= ST_SETUP;      // setup_valid still high: the parent must take the next run
            end else begin
                if (scn == `SCN_HOLD) begin
                    if (accepts == hold_target) okc(`ID_HOLD_RUNS); else viol(`ID_HOLD_RUNS);
                end
                st <= ST_POST; post_cnt = 0;
            end
        end
    endtask

    // ------------------------------------------------------------------ the process
    always @(posedge clk) begin
        if (!rst_n) begin
            st <= ST_OFF; done <= 1'b1; rng <= (SEED ^ (tb_p10_parent.seed_arg * 32'h9e37_79b1)) | 32'h1;
            rng_tog <= 1'b0;
            setup_valid <= 1'b0; proof_valid <= 1'b0; release_valid <= 1'b0;
            cur_cmd <= 3312'd0; cur_proof <= 2549'd0; inj_rst <= 1'b0;
            c_st <= C_IDLE; c_cmd_q <= 3312'd0; c_cnt <= 16'd0; c_dly <= 16'd0;
            g_cmd <= 1'b1; g_plan <= 1'b1; g_done <= 1'b1; outdone <= 1'b0; mut_extra <= 1'b0; ready_all <= 1'b0;
            stray_done <= 1'b0; probe_mode = 1'b0; rel_early_done = 1'b0; sp = 0;
            busy <= 1'b0; holding <= 1'b0; accw <= 1'b0; accw_prev <= 1'b0; rh_q <= 1'b0;
            item_active = 1'b0; post_rst = 1'b0; after_rst_rerun = 1'b0; do_inject = 1'b0; bad_item = 1'b0;
            fault_ok = 1'b1;
            prev_cv = 1'b0; prev_cr = 1'b0; prev_plv = 1'b0; prev_plr = 1'b0; prev_rr = 1'b0;
            prev_relv = 1'b0; prev_last_acc = 1'b0; prev_crec = 3312'd0; prev_prec = 285'd0;
            idle_cnt = 0; fault_seen_fp = 1'b0; can_fault_flag = 1'b0;
            ci = 0; last_i = 0; setno = 0; scn = 0; acc_n = 0; viol_mask = 64'd0;
            n_exp = 0; ebase_i = 0; accepts = 0; hold_target = 1; trig_n = 0; fp = 0; fp_cnt = 0;
            pp = 0; cp = 0; dp = 0; pg_a = 0; pg_b = 0; pg_c = 0; pg_ph = 0; cg_c = 0; dg_c = 0;
            gap_cnt = 0; rel_wait = 0; post_cnt = 0; inj_cnt = 0; rstw = 0; wd = 0; wd_max = 0;
            done_seen = 1'b0; dseen = 1'b0; rel_issued = 1'b0; rv_seen = 1'b0;
            stall_cmd_cnt = 0; stall_plan_cnt = 0; ret_cnt = 0; done_cnt = 0;
        end else begin
            // ---------------------------------------------------------- random numbers and edge events
            rng = rng ^ (rng << 13);
            rng = rng ^ (rng >> 17);
            rng = rng ^ (rng << 5);
            rnd32 = rng;
            sa_edge = setup_valid && (m_setup_ready === 1'b1);
            ca_edge = (p_cmd_valid === 1'b1) && cmd_ready_w;
            pa_edge = (m_plan_valid === 1'b1) && plan_ready_w;
            da_edge = (c_st == C_DONE) && done_ready_w;
            rh_edge = release_valid && (m_release_ready === 1'b1);
            acc_next = acc_n + (pa_edge ? 1 : 0);

            // ---------------------------------------------------------- stall gates (take effect next cycle)
            case (pp)
                0: g_plan <= 1'b1;
                1: g_plan <= rnd32[16];
                2: g_plan <= (rnd32[18:16] == 3'd0);
                3: g_plan <= (rnd32[18:16] != 3'd0);
                4: begin
                    if (pg_b <= 0) begin g_plan <= 1'b1; pg_b = 3 + (rnd32[23:20] % 13); end
                    else begin g_plan <= 1'b0; pg_b = pg_b - 1; end
                end
                5: begin
                    if (pg_a > 0) begin g_plan <= 1'b1; pg_a = pg_a - 1; end
                    else if (pg_b > 0) begin g_plan <= 1'b0; pg_b = pg_b - 1; end
                    else begin pg_a = 4 + (rnd32[28:24] % 29); pg_b = 10 + (rnd32[23:18] % 51); g_plan <= 1'b1; end
                end
                6: begin
                    if (pg_c > 0) begin g_plan <= 1'b0; pg_c = pg_c - 1; end
                    else g_plan <= rnd32[16];
                end
                7: begin g_plan <= rng_tog; rng_tog <= ~rng_tog; end
                8: g_plan <= (acc_next < pg_a);        // RST_PLAN: accept pg_a records, then stall
                9: begin                               // LONGSTALL: stall, burst, stall, free run
                    case (pg_ph)
                        0: begin g_plan <= 1'b0; pg_c = pg_c - 1; if (pg_c <= 0) pg_ph = 1; end
                        1: begin g_plan <= 1'b1; pg_a = pg_a - 1; if (pg_a <= 0) pg_ph = 2; end
                        2: begin g_plan <= 1'b0; pg_b = pg_b - 1; if (pg_b <= 0) pg_ph = 3; end
                        default: g_plan <= 1'b1;
                    endcase
                end
                default: g_plan <= 1'b1;
            endcase
            case (cp)
                2: begin
                    if (cg_c > 0 && item_active) begin g_cmd <= 1'b0; cg_c = cg_c - 1; end
                    else g_cmd <= 1'b1;
                end
                3: g_cmd <= (rnd32[19:17] == 3'd0);
                default: g_cmd <= 1'b1;
            endcase
            case (dp)
                2: begin   // counts only while the child sits in DONE
                    if (c_st == C_DONE) begin
                        if (dg_c > 0) begin g_done <= 1'b0; dg_c = dg_c - 1; end
                        else g_done <= 1'b1;
                    end else g_done <= 1'b0;
                end
                3: g_done <= (rnd32[20:19] == 2'd0);
                default: g_done <= 1'b1;
            endcase

            // ---------------------------------------------------------- protocol monitors
            if (!inj_rst && !post_rst && item_active) begin
                if ((^{m_setup_ready, p_cmd_valid, m_reg_valid, m_plan_valid, m_plan_cert,
                       m_release_ready, m_cmd_acc, m_fault}) === 1'bx) viol(`ID_XOUT);
                if (fault_ok && m_fault === 1'b1) begin
                    if (IS_CAN) begin
                        can_fault_flag = 1'b1;
                        viol(`ID_CAN_CLEAN);
                        if (err_n[`ID_CAN_CLEAN] <= 3) $display("   canonical obs_W/O fault code=%0d c_st=%0d holding=%b acc_n=%0d", p_code, c_st, holding, acc_n);
                    end else viol(`ID_FAULT_LEGAL);
                end
                if (prev_cv && !prev_cr) begin
                    if (!(p_cmd_valid === 1'b1) || !(m_cmd_rec === prev_crec)) viol(`ID_CMD_STAB);
                end
                if (prev_plv && !prev_plr) begin
                    if (!(m_plan_valid === 1'b1) || !(m_plan_rec === prev_prec)) viol(`ID_PLAN_STAB);
                end
                if (m_plan_valid === 1'b1) begin
                    if (!(holding && c_dense_w && (acc_n < n_exp))) viol(`ID_PLAN_WIN);
                    if (m_plan_cert !== 1'b1) viol(`ID_CERT);
                end
                if (prev_last_acc && m_plan_valid !== 1'b0) viol(`ID_LAST_DROP);
                if (m_plan_cert !== m_plan_valid) viol(`ID_CERT_EQ);
                if (busy && m_reg_valid === 1'b1) rv_seen = 1'b1;
                if ((holding || (busy && rv_seen)) && (m_reg_valid !== 1'b1)) viol(`ID_REGVALID);
                if (!busy && !setup_valid && (m_reg_valid !== 1'b0)) viol(`ID_REG_IDLE);
                if (busy && (m_setup_ready !== 1'b0)) viol(`ID_SETUP_BUSY);
                if (m_cmd_acc !== accw) viol(`ID_ACC_WIN);
                if (m_release_ready === 1'b1 && !(dseen || done_valid_w)) viol(`ID_REL_EARLY);
                if (prev_rr && !prev_relv && (m_release_ready !== 1'b1)) viol(`ID_REL_HOLD);
                if (!IS_CAN && !busy && idle_cnt >= 2 && (m_setup_ready !== 1'b1)) viol(`ID_SETUP_IDLE);
                if (!busy && !setup_valid) begin
                    if (m_plan_valid !== 1'b0 || m_release_ready !== 1'b0 || (!IS_CAN && p_cmd_valid !== 1'b0))
                        viol(`ID_POST);
                end
            end

            // first cycle after an injected reset: every output idle
            if (post_rst) begin
                if (m_plan_valid !== 1'b0 || p_cmd_valid === 1'b1 || m_release_ready !== 1'b0 ||
                    m_cmd_acc !== 1'b0 || m_reg_valid !== 1'b0 || m_fault !== 1'b0 ||
                    (!IS_CAN && m_setup_ready !== 1'b1)) begin
                    viol(`ID_RST_IDLE);
                end else okc(`ID_RST_IDLE);
                if (!IS_CAN && scn == `SCN_FAULT) begin
                    if (m_fault === 1'b0) okc(`ID_FAULT_CLR); else viol(`ID_FAULT_CLR);
                end
                post_rst = 1'b0;
                idle_cnt = 0;
            end

            // ---------------------------------------------------------- plan record accept
            if (item_active && !inj_rst && pa_edge) begin
                plan_tail_exp = ((acc_n % ((c_kb == 0) ? 1 : c_kb)) == ((c_kb == 0) ? 0 : c_kb - 1))
                                ? c_cmd_q[1762:1747] : 16'hFFFF;
                cons_ok = c_dense_w
                    && (m_plan_rec[31:0]    === c_cmd_q[95:64])
                    && (m_plan_rec[95:32]   === c_cmd_q[63:0])
                    && (m_plan_rec[159:96]  === c_cmd_q[1827:1764])
                    && (m_plan_rec[223:160] === c_cmd_q[1575:1512])
                    && (m_plan_rec[239:224] === acc_n[15:0]) && (acc_n < c_inlim)
                    && (m_plan_rec[268]     === c_cmd_q[1898])
                    && (m_plan_rec[284:269] === plan_tail_exp)
                    && !(!m_plan_rec[268] && (m_plan_rec[267:264] > 4'd1));
                if (cons_ok) okc(`ID_CONSUMER); else begin
                    viol(`ID_CONSUMER);
                    if (err_n[`ID_CONSUMER] <= 3) $display("   consumer rule violated: rec=%h", m_plan_rec);
                end
                if (acc_n < n_exp) begin
                    exp_rec = tb_p10_parent.exp_mem[ebase_i + acc_n];
                    if (m_plan_rec === exp_rec) okc(`ID_REC_EXP); else begin
                        viol(`ID_REC_EXP);
                        if (err_n[`ID_REC_EXP] <= 3)
                            $display("   REC mismatch item=%0d n=%0d\n     got=%h\n     exp=%h", ci, acc_n, m_plan_rec, exp_rec);
                    end
                end
                hash = fnv_rec(hash, m_plan_rec);
                acc_n = acc_n + 1;
                n_records = n_records + 1;
                if (probe_mode && scn == `SCN_FORMULA) probe_form_rec = probe_form_rec + 1;
            end

            // ---------------------------------------------------------- command / done handshakes
            if (item_active && !inj_rst) begin
                if (ca_edge) begin
                    if (m_cmd_rec === item_cmd) okc(`ID_CMD_REC); else begin
                        viol(`ID_CMD_REC);
                        if (err_n[`ID_CMD_REC] <= 2) $display("   command record differs at accept");
                    end
                    if (m_reg_valid !== 1'b1) viol(`ID_REGVALID);
                    holding <= 1'b1; accw <= 1'b1;
                end
                if (da_edge) begin
                    holding <= 1'b0;
                    if (!done_seen) rel_wait = (scn == `SCN_RST_RET) ? 100000 : rnd32[2:0];
                    done_seen = 1'b1;
                end
                if (done_valid_w) dseen = 1'b1;
            end
            if (da_edge) outdone <= 1'b1;
            else if (rh_edge || st == ST_PICK || st == ST_RSTWAIT) outdone <= 1'b0;

            // ---------------------------------------------------------- child emulator
            if (!rst_loc_n) begin
                c_st <= C_IDLE; c_cnt <= 16'd0; c_dly <= 16'd0; outdone <= 1'b0; mut_extra <= 1'b0;
            end else begin
                mut_extra <= 1'b0;
                case (c_st)
                    C_IDLE: if (ca_edge) begin
                        c_cmd_q <= m_cmd_rec; c_cnt <= 16'd0;
                        if (wait_dly_cfg == 0) begin c_st <= C_RUN; c_dly <= nd_cfg; end
                        else begin c_st <= C_WAIT; c_dly <= wait_dly_cfg; end
                    end
                    C_WAIT: begin
                        if (c_dly == 0) begin
                            c_st <= C_RUN;
                            if (!c_dense_w) c_dly <= nd_cfg;
                        end else c_dly <= c_dly - 16'd1;
                    end
                    C_RUN: begin
                        if (c_dense_w) begin
                            if (pa_edge) begin
                                c_cnt <= c_cnt + 16'd1;
                                if (c_cnt + 16'd1 == c_inlim) begin
                                    if (mutating && mut == 10) mut_extra <= 1'b1;
                                    if (scn == `SCN_FASTDONE && fast_d == 0) c_st <= C_DONE;
                                    else begin
                                        c_st <= C_DRAIN;
                                        c_dly <= (scn == `SCN_FASTDONE) ? (fast_d - 1) : drain_cfg;
                                    end
                                end
                            end
                        end else begin
                            if (c_dly == 0) begin
                                c_st <= C_DRAIN; c_dly <= (scn == `SCN_FASTDONE) ? 0 : drain_cfg;
                            end else c_dly <= c_dly - 16'd1;
                        end
                    end
                    C_DRAIN: begin
                        if (c_dly == 0) c_st <= C_DONE; else c_dly <= c_dly - 16'd1;
                    end
                    C_DONE: if (da_edge) c_st <= C_IDLE;
                    default: c_st <= C_IDLE;
                endcase
            end

            // ---------------------------------------------------------- counters for the reset triggers
            if (p_cmd_valid === 1'b1 && !cmd_ready_w) stall_cmd_cnt = stall_cmd_cnt + 1; else stall_cmd_cnt = 0;
            if (m_plan_valid === 1'b1 && !plan_ready_w) stall_plan_cnt = stall_plan_cnt + 1; else stall_plan_cnt = 0;
            if (c_st == C_DONE && !done_ready_w) done_cnt = done_cnt + 1; else done_cnt = 0;
            if (m_release_ready === 1'b1) ret_cnt = ret_cnt + 1; else ret_cnt = 0;
            if (!busy) idle_cnt = idle_cnt + 1; else idle_cnt = 0;

            // ---------------------------------------------------------- driver FSM
            // reset in each phase: trigger conditions (setup not yet accepted counts as the CMD phase)
            if ((st == ST_SETUP || st == ST_ACT) && !after_rst_rerun && !do_inject) begin
                case (scn)
                    `SCN_RST_CMD:  if (stall_cmd_cnt >= 12) do_inject = 1'b1;
                    `SCN_RST_PLAN: if (st == ST_ACT && acc_n == trig_n && stall_plan_cnt >= 8) do_inject = 1'b1;
                    `SCN_RST_DONE: if (st == ST_ACT && done_cnt >= 10) do_inject = 1'b1;
                    `SCN_RST_RET:  if (st == ST_ACT && ret_cnt >= 10 && !release_valid) do_inject = 1'b1;
                    default: begin end
                endcase
            end
            if (IS_CAN && can_fault_flag && (st == ST_GAP || st == ST_SETUP || st == ST_ACT)) begin
                // a canonical W/O fault is sticky until reset: abandon the command and reset the adapter
                bad_item = 1'b1; can_fault_flag = 1'b0; do_inject = 1'b0;
                setup_valid <= 1'b0; proof_valid <= 1'b0; release_valid <= 1'b0;
                busy <= 1'b0; holding <= 1'b0; accw <= 1'b0;
                inj_rst <= 1'b1; inj_cnt = 2; st <= ST_RSTINJ;
            end else if (do_inject) begin
                n_resets = n_resets + 1;
                setup_valid <= 1'b0; proof_valid <= 1'b0; release_valid <= 1'b0;
                busy <= 1'b0; holding <= 1'b0; accw <= 1'b0;
                inj_rst <= 1'b1; inj_cnt = 1 + (rnd32[1:0] % 3); st <= ST_RSTINJ;
                do_inject = 1'b0; after_rst_rerun = 1'b1;
            end else
            case (st)
                ST_OFF: begin
                    if (go) begin
                        ci = first; last_i = last; done <= 1'b0; st <= ST_PICK;
                        setno = tb_p10_parent.cur_set;
                        if (maxitem > 0 && last_i > maxitem) last_i = maxitem;
                    end
                end
                ST_PICK: begin
                    if (ci >= last_i) begin
                        done <= 1'b1; st <= ST_OFF;
                    end else begin
                        meta = tb_p10_parent.meta_mem[ci];
                        fl = meta[39:32]; scn0 = meta[47:40];
                        if ((IS_CAN && fl[6]) || (!IS_CAN && fl[7])) begin
                            ci = ci + 1;
                        end else begin
                            item_cmd = tb_p10_parent.cmd_mem[ci];
                            item_proof = tb_p10_parent.proof_mem[ci];
                            n_exp = meta[15:0];
                            ebase_i = tb_p10_parent.ebase[ci];
                            scn = scn0; after_rst_rerun = 1'b0; do_inject = 1'b0; bad_item = 1'b0;
                            ready_all <= (scn0 == `SCN_READYHIGH);
                            if (item_cmd[1861:1860] == 2'd0) begin
                                if (n_exp == item_cmd[2445:2437] * item_cmd[1746:1740]) okc(`ID_EXPCNT);
                                else viol(`ID_EXPCNT);
                            end else begin
                                if (n_exp == 0) okc(`ID_EXPCNT); else viol(`ID_EXPCNT);
                            end
                            cls_use[meta[19:16]] = cls_use[meta[19:16]] + 1;
                            scn_use[scn] = scn_use[scn] + 1;
                            pick_profiles;
                            wd_max = mutating ? (3000 + n_exp * 10) : (40000 + n_exp * 60);
                            cur_cmd <= item_cmd; cur_proof <= item_proof;
                            accepts = 0; hold_target = (scn == `SCN_HOLD) ? 2 : 1;
                            item_active = 1'b1; viol_mask = 64'd0; wd = 0;
                            fault_ok = (scn != `SCN_FAULT && scn != `SCN_SPURIOUS);
                            probe_mode = (scn0 == `SCN_RELEARLY) || (scn0 == `SCN_FORMULA); rel_early_done = 1'b0; stray_done <= 1'b0;
                            gap_cnt = rnd32[9:8];
                            st <= ST_GAP;
                            if (verbose != 0)
                                $display("TB_P10_PARENT: [%0s] set=%0d item=%0d cls=%0d scn=%0d n=%0d prof(plan=%0d cmd=%0d done=%0d)",
                                         SIDE, setno, ci, meta[19:16], scn, n_exp, pp, cp, dp);
                        end
                    end
                end
                ST_GAP: begin
                    wd = wd + 1;
                    if (gap_cnt > 0) gap_cnt = gap_cnt - 1;
                    else if (scn == `SCN_FAULT) begin
                        st <= ST_FPROBE; fp = 0; fp_cnt = 0;
                    end else if (scn == `SCN_SPURIOUS) begin
                        st <= ST_STRAY; sp = 0;
                    end else begin
                        setup_valid <= 1'b1; proof_valid <= 1'b1; st <= ST_SETUP;
                    end
                end
                ST_SETUP: begin
                    wd = wd + 1;
                    if (scn == `SCN_PULSE) begin
                        // exactly one cycle of setup_valid && proof_valid, inputs scrambled afterwards
                        setup_valid <= 1'b0; proof_valid <= 1'b0;
                        cur_cmd <= ~item_cmd; cur_proof <= ~item_proof;
                    end
                    if (sa_edge) begin
                        busy <= 1'b1; accepts = accepts + 1; n_runs = n_runs + 1;
                        start_run;
                        if (scn == `SCN_HOLD && accepts < hold_target) begin
                            // setup_valid && proof_valid stay asserted through the command
                        end else if (scn != `SCN_PULSE) setup_valid <= 1'b0;
                        if (scn == `SCN_EARLYREL) release_valid <= 1'b1;
                        st <= ST_ACT;
                    end else if (scn == `SCN_PULSE) begin
                        viol(`ID_PULSE);          // idle parent without setup_ready: the pulse was lost
                        bad_item = 1'b1; st <= ST_POST; post_cnt = 0;
                    end else if (wd > 600) begin
                        viol(`ID_ITEM_DONE);
                        $display("TB_P10_PARENT: setup not accepted side=%0s set=%0d item=%0d", SIDE, setno, ci);
                        bad_item = 1'b1;
                        setup_valid <= 1'b0; proof_valid <= 1'b0; release_valid <= 1'b0;
                        inj_rst <= 1'b1; inj_cnt = 2; st <= ST_RSTINJ;
                    end
                end
                ST_ACT: begin
                    wd = wd + 1;
                    if (scn == `SCN_PULSE) begin
                        cur_cmd <= ~item_cmd ^ {3312{rnd32[5]}}; cur_proof <= ~item_proof ^ {2549{rnd32[6]}};
                    end
                    // release_valid after the done handshake (probe 14: as soon as release_ready is high)
                    if (scn == `SCN_RELEARLY) begin
                        if (!rel_issued && (m_release_ready === 1'b1)) begin release_valid <= 1'b1; rel_issued = 1'b1; end
                    end else if (done_seen && !rel_issued && scn != `SCN_EARLYREL) begin
                        if (rel_wait > 0) rel_wait = rel_wait - 1;
                        else begin release_valid <= 1'b1; rel_issued = 1'b1; end
                    end
                    if (rel_early_done && done_seen) begin
                        finish_item;                      // probe: the child's done acknowledge came after the release
                    end else if (rh_edge) begin
                        release_valid <= 1'b0;
                        if (!(scn == `SCN_HOLD && accepts < hold_target)) proof_valid <= 1'b0;
                        busy <= 1'b0; accw <= 1'b0;
                        if (done_seen || scn != `SCN_RELEARLY) holding <= 1'b0;
                        if (!done_seen && scn == `SCN_RELEARLY) begin
                            rel_early_done = 1'b1; probe_early_rel = probe_early_rel + 1;
                        end else if (!done_seen) begin
                            viol(`ID_REL_EARLY); viol(`ID_EARLYREL);
                            bad_item = 1'b1; setup_valid <= 1'b0; proof_valid <= 1'b0;
                            inj_rst <= 1'b1; inj_cnt = 2; st <= ST_RSTINJ;
                        end else begin
                            finish_item;
                        end
                    end else if (wd > wd_max) begin
                        viol(`ID_ITEM_DONE);
                        $display("TB_P10_PARENT: item timeout side=%0s set=%0d item=%0d scn=%0d acc_n=%0d/%0d c_st=%0d",
                                 SIDE, setno, ci, scn, acc_n, n_exp, c_st);
                        bad_item = 1'b1;
                        setup_valid <= 1'b0; proof_valid <= 1'b0; release_valid <= 1'b0;
                        busy <= 1'b0; holding <= 1'b0; accw <= 1'b0;
                        inj_rst <= 1'b1; inj_cnt = 2; st <= ST_RSTINJ;
                    end
                end
                ST_STRAY: begin
                    // reduced parent only: stray inputs in IDLE (done pulse, release_valid, proof_valid alone)
                    wd = wd + 1;
                    sp = sp + 1;
                    case (sp)
                        1: begin stray_done <= 1'b1; release_valid <= 1'b1; proof_valid <= 1'b1; end
                        2: stray_done <= 1'b0;
                        4: release_valid <= 1'b0;
                        6: proof_valid <= 1'b0;
                        8: begin setup_valid <= 1'b1; proof_valid <= 1'b1; st <= ST_SETUP; end
                        default: begin end
                    endcase
                end
                ST_POST: begin
                    post_cnt = post_cnt + 1;
                    if (post_cnt >= 4) begin
                        item_active = 1'b0; n_items = n_items + 1;
                        ci = ci + 1; st <= ST_PICK;
                    end
                end
                ST_RSTINJ: begin
                    inj_cnt = inj_cnt - 1;
                    if (inj_cnt <= 0) begin
                        inj_rst <= 1'b0; post_rst = 1'b1; st <= ST_RSTWAIT; rstw = 3;
                    end
                end
                ST_RSTWAIT: begin
                    if (rstw > 0) rstw = rstw - 1;
                    else if (bad_item) begin       // abandoned item (timeout / early release): move on
                        item_active = 1'b0; n_items = n_items + 1; ci = ci + 1; st <= ST_PICK;
                    end else begin                  // re-run the same item without the reset scenario
                        scn = `SCN_NORMAL; ready_all <= 1'b0; probe_mode = 1'b0; rel_early_done = 1'b0; stray_done <= 1'b0;
                        rerun_profiles;
                        wd = 0; viol_mask = 64'd0; accepts = 0; hold_target = 1; fault_ok = 1'b1;
                        cur_cmd <= item_cmd; cur_proof <= item_proof;
                        gap_cnt = 1; st <= ST_GAP;
                    end
                end
                ST_FPROBE: begin
                    // reduced parent only: setup_valid without proof_valid raises the sticky fault
                    // (fp 0: offer setup alone for fp_len cycles, 1: drop it and give the fault 4 cycles
                    //  to appear, 2: the fault must stay set for 24 cycles, then reset clears it)
                    wd = wd + 1;
                    if (m_fault === 1'b1) fault_seen_fp = 1'b1;
                    case (fp)
                        0: begin
                            setup_valid <= 1'b1; proof_valid <= 1'b0; fp = 1; fp_cnt = 0;
                            fault_seen_fp = 1'b0; fp_len = 1 + (rnd32[3:2] % 3);
                        end
                        1: begin
                            fp_cnt = fp_cnt + 1;
                            if (fp_cnt >= fp_len) begin setup_valid <= 1'b0; fp = 2; fp_cnt = 0; end
                        end
                        2: begin
                            fp_cnt = fp_cnt + 1;
                            if (fp_cnt == 5) begin
                                if (fault_seen_fp) okc(`ID_FAULT_SET); else viol(`ID_FAULT_SET);
                            end
                            if (fp_cnt > 5 && fault_seen_fp && (m_fault !== 1'b1)) viol(`ID_FAULT_STICKY);
                            if (fp_cnt >= 30) begin
                                if (fault_seen_fp) okc(`ID_FAULT_STICKY);
                                inj_rst <= 1'b1; inj_cnt = 1; n_resets = n_resets + 1; after_rst_rerun = 1'b1;
                                st <= ST_RSTINJ; fp = 3;
                            end
                        end
                        default: begin end
                    endcase
                end
                default: st <= ST_OFF;
            endcase

            // ---------------------------------------------------------- end-of-cycle captures
            prev_cv = (p_cmd_valid === 1'b1); prev_cr = cmd_ready_w; prev_crec = m_cmd_rec;
            prev_plv = (m_plan_valid === 1'b1); prev_plr = plan_ready_w; prev_prec = m_plan_rec;
            prev_rr = (m_release_ready === 1'b1); prev_relv = release_valid;
            prev_last_acc = pa_edge && (acc_n == n_exp) && item_active;
            accw_prev <= accw;
            rh_q <= rh_edge;
        end
    end
endmodule

// ============================================================================
// Top
// ============================================================================
module tb_p10_parent;
    localparam MAXITEM = 4096;
    localparam MAXEXP  = 1048576;

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // stimulus / expected memories (loaded per set)
    reg [3311:0] cmd_mem   [0:MAXITEM-1];
    reg [2548:0] proof_mem [0:MAXITEM-1];
    reg [63:0]   meta_mem  [0:MAXITEM-1];
    reg [284:0]  exp_mem   [0:MAXEXP-1];
    integer      ebase     [0:MAXITEM];
    // per-command results of both sides (three-way compare)
    reg [63:0]   res_hash_d [0:MAXITEM-1];
    reg [63:0]   res_hash_c [0:MAXITEM-1];
    reg [15:0]   res_cnt_d  [0:MAXITEM-1];
    reg [15:0]   res_cnt_c  [0:MAXITEM-1];
    reg          res_ok_d   [0:MAXITEM-1];
    reg          res_ok_c   [0:MAXITEM-1];
    integer      cur_set;

    reg          go;
    reg [15:0]   first, last;
    wire         d_done, c_done;
    wire [31:0]  d_checks, d_errors, c_checks, c_errors;
    reg [31:0]   seed_arg;

    initial begin
        if (!$value$plusargs("SEED=%d", seed_arg)) seed_arg = 1;
    end

    p10par_side #(.IS_CAN(0), .SEED(32'h1357_9bdf)) u_dut (
        .clk(clk), .rst_n(rst_n), .go(go), .first(first), .last(last),
        .done(d_done), .checks(d_checks), .errors(d_errors));
    p10par_side #(.IS_CAN(1), .SEED(32'h2468_ace1)) u_can (
        .clk(clk), .rst_n(rst_n), .go(go), .first(first), .last(last),
        .done(c_done), .checks(c_checks), .errors(c_errors));

    // ------------------------------------------------------------------ sequencing
    reg [8*256-1:0] refdir;
    reg [8*300-1:0] path;
    integer nsets, setsel, s, n, i, fd, rc;
    integer total_exp, items_run;
    reg [63:0] tmp_meta;
    integer top_checks, top_errors, wdog;
    integer three_pass, three_fail, three_skip;
    integer cls_total [0:15];
    integer flag_total [0:7];
    reg     node_seen [0:255];
    integer n_nodes;
    integer set_t0;
    integer maxitem_top;
    integer sets_run, k2;
    integer d_items0, c_items0, exp_d_items, exp_c_items;

    initial begin
        top_checks = 0; top_errors = 0; three_pass = 0; three_fail = 0; three_skip = 0; sets_run = 0;
        go = 1'b0; first = 16'd0; last = 16'd0; cur_set = 0;
        for (i = 0; i < 16; i = i + 1) cls_total[i] = 0;
        for (i = 0; i < 8; i = i + 1) flag_total[i] = 0;
        for (i = 0; i < 256; i = i + 1) node_seen[i] = 1'b0;
        if (!$value$plusargs("REFDIR=%s", refdir)) begin
            $display("TB_P10_PARENT: FAIL no +REFDIR given");
            $fatal(1, "no REFDIR");
        end
        if (!$value$plusargs("NSETS=%d", nsets)) nsets = 1;
        if (!$value$plusargs("SETSEL=%h", setsel)) setsel = 32'hffff_ffff;
        if (!$value$plusargs("WDOG=%d", wdog)) wdog = 60000000;
        if (!$value$plusargs("MAXITEM=%d", maxitem_top)) maxitem_top = 0;
        repeat (6) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;
        repeat (4) @(posedge clk);
        for (s = 0; s < nsets; s = s + 1) begin
            if ((setsel >> s) & 1) begin
                cur_set = s;
                // ---- load set s
                $sformat(path, "%0s/set%0d.meta.hex", refdir, s);
                fd = $fopen(path, "r");
                if (fd == 0) begin
                    $display("TB_P10_PARENT: FAIL cannot open %0s", path);
                    $fatal(1, "missing set file");
                end
                n = 0;
                rc = $fscanf(fd, "%h\n", tmp_meta);
                while (rc == 1) begin n = n + 1; rc = $fscanf(fd, "%h\n", tmp_meta); end
                $fclose(fd);
                if (n > MAXITEM || n == 0) begin
                    $display("TB_P10_PARENT: FAIL set %0d has %0d items (limit %0d)", s, n, MAXITEM);
                    $fatal(1, "bad item count");
                end
                $readmemh(path, meta_mem, 0, n - 1);
                $sformat(path, "%0s/set%0d.cmd.hex", refdir, s);
                $readmemh(path, cmd_mem, 0, n - 1);
                $sformat(path, "%0s/set%0d.proof.hex", refdir, s);
                $readmemh(path, proof_mem, 0, n - 1);
                total_exp = 0;
                for (i = 0; i < n; i = i + 1) begin
                    ebase[i] = total_exp;
                    total_exp = total_exp + meta_mem[i][15:0];
                    res_ok_d[i] = 1'b0; res_ok_c[i] = 1'b0; res_cnt_d[i] = 16'd0; res_cnt_c[i] = 16'd0;
                    res_hash_d[i] = 64'd0; res_hash_c[i] = 64'd0;
                end
                ebase[n] = total_exp;
                if (total_exp > MAXEXP) begin
                    $display("TB_P10_PARENT: FAIL set %0d needs %0d expected records (limit %0d)", s, total_exp, MAXEXP);
                    $fatal(1, "too many expected records");
                end
                if (total_exp > 0) begin
                    $sformat(path, "%0s/set%0d.exp.hex", refdir, s);
                    $readmemh(path, exp_mem, 0, total_exp - 1);
                end
                // ---- run both sides over the set
                set_t0 = cyc;
                d_items0 = u_dut.n_items; c_items0 = u_can.n_items;
                @(negedge clk); first = 16'd0; last = n; go = 1'b1;
                @(negedge clk); go = 1'b0;
                repeat (3) @(posedge clk);
                wait (d_done && c_done);
                repeat (4) @(posedge clk);
                items_run = (maxitem_top > 0 && n > maxitem_top) ? maxitem_top : n;
                // ---- three-way compare per command
                for (i = 0; i < items_run; i = i + 1) begin
                    if (meta_mem[i][38] || meta_mem[i][39]) begin
                        three_skip = three_skip + 1;           // DUT-only / canonical-only item
                    end else begin
                        top_checks = top_checks + 1;
                        if (res_cnt_d[i] === res_cnt_c[i] && res_hash_d[i] === res_hash_c[i]) begin
                            three_pass = three_pass + 1;
                        end else begin
                            top_errors = top_errors + 1; three_fail = three_fail + 1;
                            if (three_fail <= 10)
                                $display("TB_P10_PARENT: ERROR id=21 THREEWAY set=%0d item=%0d dut(cnt=%0d hash=%h) can(cnt=%0d hash=%h) exp_cnt=%0d",
                                         s, i, res_cnt_d[i], res_hash_d[i], res_cnt_c[i], res_hash_c[i], meta_mem[i][15:0]);
                        end
                    end
                    cls_total[meta_mem[i][19:16]] = cls_total[meta_mem[i][19:16]] + 1;
                    for (k2 = 0; k2 < 8; k2 = k2 + 1) if (meta_mem[i][32 + k2]) flag_total[k2] = flag_total[k2] + 1;
                    if (meta_mem[i][19:16] == 4'd1 || meta_mem[i][19:16] == 4'd2) node_seen[meta_mem[i][55:48]] = 1'b1;
                end
                exp_d_items = 0; exp_c_items = 0;
                for (i = 0; i < items_run; i = i + 1) begin
                    if (!meta_mem[i][39]) exp_d_items = exp_d_items + 1;
                    if (!meta_mem[i][38]) exp_c_items = exp_c_items + 1;
                end
                top_checks = top_checks + 1;
                if ((u_dut.n_items - d_items0) != exp_d_items || (u_can.n_items - c_items0) != exp_c_items) begin
                    top_errors = top_errors + 1;
                    $display("TB_P10_PARENT: ERROR id=33 SET_COUNT set=%0d dut ran %0d/%0d items, canonical ran %0d/%0d items",
                             s, u_dut.n_items - d_items0, exp_d_items, u_can.n_items - c_items0, exp_c_items);
                end
                sets_run = sets_run + 1;
                $display("TB_P10_PARENT: set %0d done: items=%0d exp_records=%0d cycles=%0d dut(checks=%0d errors=%0d) can(checks=%0d errors=%0d)",
                         s, items_run, total_exp, cyc - set_t0, d_checks, d_errors, c_checks, c_errors);
            end
        end
        finish_run;
    end

    task finish_run;
        integer k, tot_checks, tot_errors;
        begin
            tot_checks = d_checks + c_checks + top_checks;
            tot_errors = d_errors + c_errors + top_errors;
            $display("TB_P10_PARENT: COVERAGE sets run=%0d; three-way compared commands=%0d (pass=%0d fail=%0d), DUT-only items outside the 3-way=%0d",
                     sets_run, three_pass + three_fail, three_pass, three_fail, three_skip);
            $display("TB_P10_PARENT: COVERAGE plan records compared dut=%0d can=%0d; command runs dut=%0d can=%0d; resets injected dut=%0d can=%0d",
                     u_dut.n_records, u_can.n_records, u_dut.n_runs, u_can.n_runs, u_dut.n_resets, u_can.n_resets);
            $display("TB_P10_PARENT: COVERAGE items by class real-dense=%0d real-other=%0d null=%0d shape=%0d kmask=%0d rand=%0d dir=%0d formula-probe=%0d",
                     cls_total[1], cls_total[2], cls_total[3], cls_total[4], cls_total[5], cls_total[6], cls_total[7], cls_total[8]);
            n_nodes = 0;
            for (k = 0; k < 256; k = k + 1) if (node_seen[k]) n_nodes = n_nodes + 1;
            $display("TB_P10_PARENT: COVERAGE flags dense=%0d s1=%0d node-template=%0d last-tile=%0d last-group=%0d null-template=%0d; distinct conv nodes covered=%0d",
                     flag_total[0], flag_total[1], flag_total[2], flag_total[3], flag_total[4], flag_total[5], n_nodes);
            $display("TB_P10_PARENT: COVERAGE plan-gate profile use dut: %0d %0d %0d %0d %0d %0d %0d %0d p8=%0d p9=%0d | can: %0d %0d %0d %0d %0d %0d %0d %0d p8=%0d p9=%0d",
                     u_dut.prof_use[0], u_dut.prof_use[1], u_dut.prof_use[2], u_dut.prof_use[3], u_dut.prof_use[4],
                     u_dut.prof_use[5], u_dut.prof_use[6], u_dut.prof_use[7], u_dut.prof_use[8], u_dut.prof_use[9],
                     u_can.prof_use[0], u_can.prof_use[1], u_can.prof_use[2], u_can.prof_use[3], u_can.prof_use[4],
                     u_can.prof_use[5], u_can.prof_use[6], u_can.prof_use[7], u_can.prof_use[8], u_can.prof_use[9]);
            $display("TB_P10_PARENT: COVERAGE scenario items dut: normal=%0d pulse=%0d hold=%0d earlyrel=%0d rst(cmd,plan,done,ret)=%0d,%0d,%0d,%0d fault=%0d donestall=%0d fastdone=%0d longstall=%0d readyhigh=%0d spurious=%0d relearly=%0d formula=%0d",
                     u_dut.scn_use[0], u_dut.scn_use[1], u_dut.scn_use[2], u_dut.scn_use[3], u_dut.scn_use[4],
                     u_dut.scn_use[5], u_dut.scn_use[6], u_dut.scn_use[7], u_dut.scn_use[8], u_dut.scn_use[9],
                     u_dut.scn_use[10], u_dut.scn_use[11], u_dut.scn_use[12], u_dut.scn_use[13], u_dut.scn_use[14], u_dut.scn_use[15]);
            if (u_dut.probe_items != 0)
                $display("TB_P10_PARENT: NOTE probe SCN_RELEARLY (informational, not counted): %0d commands, release completed before the child's done acknowledge in %0d, conv_cmd_registry_valid fell while the child still held the command in %0d cycles",
                         u_dut.probe_items, u_dut.probe_early_rel, u_dut.probe_regdrop);
            if (u_dut.probe_form_items != 0)
                $display("TB_P10_PARENT: NOTE probe SCN_FORMULA (informational, not counted): %0d out-of-contract commands, %0d plan records compared with the Plan 3.12.4 formulas, %0d differ",
                         u_dut.probe_form_items, u_dut.probe_form_rec, u_dut.probe_form_bad);
            for (k = 0; k < `NIDS; k = k + 1) begin
                if (u_dut.cov_n[k] != 0 || u_can.cov_n[k] != 0)
                    $display("TB_P10_PARENT: COVERAGE id=%0d evaluated dut=%0d can=%0d  errors dut=%0d can=%0d",
                             k, u_dut.cov_n[k], u_can.cov_n[k], u_dut.err_n[k], u_can.err_n[k]);
            end
            if (tot_errors == 0)
                $display("TB_P10_PARENT: PASS checks=%0d errors=0", tot_checks);
            else begin
                $display("TB_P10_PARENT: FAIL checks=%0d errors=%0d (dut=%0d can=%0d top=%0d)",
                         tot_checks, tot_errors, d_errors, c_errors, top_errors);
                $fatal(1, "TB_P10_PARENT failed");
            end
            $finish;
        end
    endtask

    // global watchdog
    always @(posedge clk) begin
        if (cyc > wdog) begin
            $display("TB_P10_PARENT: FAIL global watchdog at cycle %0d", cyc);
            $fatal(1, "watchdog");
        end
    end
endmodule
