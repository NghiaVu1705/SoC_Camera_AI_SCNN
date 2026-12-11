// tb_p10_job.v - independent DV testbench for the P10 CSR / sequencer job path
// (Verification Plan VM-01b; DV lane C for RTL Plan P8-01b / P8-02b).
//
// Written from Specification v2.4 Appendix D (D.1 descriptor, D.2 parameter table, D.3 ENGINE CSR, D.5
// FAULT_INFO and interrupts, D.11 job model) and CR-P0-01 / CR-P0-07 / CR-P0-10.  The port lists of
// eits_p10_sequencer / eits_p10_csr were read for the instantiation only; neither the RTL bodies, the RTL
// author's testbenches nor the lane report were used.  The expected values come from
//   * constants and bit slices transcribed from the Spec (this file), and
//   * the node-level reference model Verification/p10/p10_job_ref.py, which writes the scripts played here.
//
// DUT: eits_p10_sequencer (with eits_p10_csr + eits_p10_prog_store + eits_p10_crc8_120 below it).
//
// What runs
//   1. directed tests, expectations written in this file (task dt_all):
//        dt_regs         D3 read-only/constant registers, JOB_DESC/WROW_BASE/WPARAM_BASE field masks and isolation,
//                        unlisted offsets read 0, CTRL/STATUS/OWNER_STATUS input pass-through, CYCLE_CNT
//        dt_hostctrl     CR-P0-01 HOST_CTRL read-back at bit 1, HOST_IDX read-back, firmware read-modify-write
//                        without flush/soft_reset side effect (the half-assembled 128-bit word survives)
//        dt_latch        CR-P0-07/10: context latched at an accepted JOB_SUBMIT, later register writes only reach
//                        the next job, a submit dropped by ENABLE=0 latches nothing, absolute weight addresses
//                        with all-ones WROW_BASE/WPARAM_BASE and maximal parameter fields (13 / 21 bit adders)
//        dt_submit_rules JOB_SUBMIT while busy -> FAULT 0x06 (five phases of the running job), a faulted job does
//                        not complete when node_done arrives late, submit ignored while FAULT, back-to-back
//                        submit right after DONE
//        dt_watchdog     WATCHDOG register, expiry time for three thresholds, expiry counted from the last
//                        engine_progress pulse, long node with progress completes, no expiry while idle, latch
//        dt_sb2          SCOREBOARD0..2 layout (busy_count / busy_any / fault_any / done[83:64]) and hold
//        dt_irq          IRQ_STATUS / IRQ_MASK / CTRL.IRQ_EN / W1C for job events
//        dt_srst         SOFT_RESET at 25 phases of a job followed by a job that must run (stale CRC / FSM state)
//        dt_srst_tight   JOB_SUBMIT then SOFT_RESET and SOFT_RESET then JOB_SUBMIT in consecutive APB transfers
//        dt_probe        OBSERVE only: behaviour the Spec does not define (G=0, param_idx>=84, dependency index
//                        in [PROG_COUNT,84), looping chain, CUR_NODE/IRQ/JOB_DONE_ID after SOFT_RESET ...)
//        dt_idle_noise   OBSERVE only: node_done / engine_progress with no job, node_done before the dispatch
//        dt_cycles       CYCLES of a ~140000-cycle job (counter width)
//        dt_bundle       (+BUNDLE=<dir>) the real 84-node bundle read from desc.hex / param.hex, chains derived here
//   2. script suites  +SUITE0=<prefix> .. +SUITE5=<prefix>  (<prefix>.scr/.trc/.cnt written by p10_job_ref.py):
//        entry   synthetic table: START_NODE 0/47/60/72, re-runs, MODEL field ignored, mid-chain and one-node
//                entries, 84-node chain, PROG_COUNT limits and clamps, dropped submits, 32-bit job codes
//        fault   every FAULT_INFO cause (0x01 op/profile/next/START_NODE, 0x02 C/H/W/G/tile incl. C>128 and the
//                accepted limits, 0x03 single-bit CRC flips, 0x04 five kinds of engine silence, 0x05 unmet /
//                invalid / self / forward dependency, 0x06 in dt_submit_rules, 0x07..0x0B and wload_error through
//                node_fault / ext_fault_code) with cause, slot, IRQ, scoreboard, recovery and priority CRC > DECODE > DEP
//        random  fixed-seed job mix: plain jobs from any node, patched descriptors, engine fault / hang injection,
//                aborts by SOFT_RESET, dropped submits, PROG_COUNT games, register noise, random environment timing
//        bundle  the real 84-node bundle (gen_p10_program.py --hex-dir output) loaded through the APB HOST
//                window, the four jobs in both orders
//   3. always-on environment model (ready / node_done / output_retired / wload_done / owner / quiescence /
//      engine_progress / fault injection) and monitors:
//        * scoreboard bit rules of D.11 every cycle (a bit may change only for the node the job is on; 0->1 only
//          after node_done and output_retired; 1->0 only inside a job; set within 24 cycles of the evidence),
//          full 84-bit vector compared at every dispatch handshake
//        * dispatch fields vs the Spec decode of the descriptor / parameter row (param_idx honoured), absolute
//          weight address, payload stability, no dispatch while a reload is pending, reload count per node
//          (R-EX-02), chain order and length
//        * job context ports, job_start / ctrl_soft_reset pulse counts, APB pready/pslverr, X/Z on control outputs
//
// Result classes: MISMATCH (counted, TB FAIL) / WARN (source/type fields the Spec only implies; counted
// separately, not a failure) / OBSERVE (the Spec is silent; logged only).
//
// Not covered (and why): cycle latencies of the FSM states (Spec silent); source/type of causes emitted outside the
// CSR (WARN only); the 'quiescence violation' half of cause 0x06 (no stimulus defined); cause 0x0B raised by an
// illegal internal FSM state (unreachable without force/deposit); PRE_* window and DMA_STATUS content (outside the
// sequencer / pass-through); PROG_BASE/PARAM_BASE (DDR addresses, unused); HOST window beyond HOST_CTRL / HOST_IDX
// (tb_p10_abi covers it); a disp_ready that toggles every cycle (the engine holds it as a level until
// disp_valid falls); wait states (pready = 1).
//
// Plusargs: +SUITEn=<prefix>  +BUNDLE=<dir with desc.hex/param.hex>  +NODIRECTED  +FASTFAIL  +VERBOSE  +TRACE_FROM=<cyc> +TRACE_TO=<cyc>
// Verdict line (printed last):  TB_P10_JOB: PASS checks=N errors=0   or   TB_P10_JOB: FAIL checks=N errors=M
`timescale 1ns/1ps
module tb_p10_job;
    localparam integer RECW      = 24;
    localparam integer SCR_WORDS = 1 << 20;
    localparam integer TRC_WORDS = 1 << 18;
    localparam integer CLK_MHZ   = 100;

    localparam [31:0] OP_END = 0, OP_SUBMIT = 1, OP_WRREG = 2, OP_PATCH = 3, OP_ENV = 4, OP_SRESET = 5,
                      OP_RDCHK = 6, OP_WAIT = 7, OP_W1C = 8, OP_ABORT = 9, OP_NOTE = 10;

    // CSR offsets (Spec D.3)
    localparam [11:0] A_ID = 12'h000, A_CTRL = 12'h004, A_STATUS = 12'h008, A_IRQ_ST = 12'h00C,
                      A_JOB_DESC = 12'h010, A_SUBMIT = 12'h014, A_DONE_ID = 12'h018, A_FAULT = 12'h01C,
                      A_CYCLES = 12'h020, A_VERSION = 12'h024, A_CAPS = 12'h028, A_CLK_INFO = 12'h02C,
                      A_CYCLE_CNT = 12'h030, A_ST_STATUS = 12'h044, A_PROG_BASE = 12'h050,
                      A_PROG_COUNT = 12'h054, A_CUR = 12'h058, A_SB0 = 12'h05C, A_SB1 = 12'h060,
                      A_SB2 = 12'h064, A_OWNER = 12'h068, A_WDOG = 12'h06C, A_DMA_ST = 12'h070,
                      A_IRQ_MASK = 12'h074, A_PARAM_BASE = 12'h078, A_PARAM_COUNT = 12'h07C,
                      A_HOST_IDX = 12'h080, A_HOST_DATA = 12'h084, A_HOST_STAT = 12'h088,
                      A_HOST_CTRL = 12'h08C, A_WROW = 12'h090, A_WPARAM = 12'h094;

    // coverage tags
    localparam integer T_GEN = 0, T_REG = 1, T_LATCH = 2, T_ABS = 3, T_ENTRY = 4, T_DISP = 5, T_DONE = 6,
                       T_SB = 7, T_HOST = 8, T_DEP = 9, T_START = 10, T_SHAPE = 11, T_CRC = 12,
                       T_DESC = 13, T_WDOG = 14, T_BUSY = 15, T_EXT = 16, T_SRST = 17, T_IRQ = 18,
                       T_RAND = 19, T_RELOAD = 20, T_OWNER = 21, T_APB = 22, T_PORT = 23,
                       T_BUNDLE = 24, T_CYC = 25, T_X = 26, T_SCR = 27, T_NTAG = 28;

    // ------------------------------------------------------------------ clock / reset
    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    // ------------------------------------------------------------------ DUT signals
    reg         psel = 1'b0, penable = 1'b0, pwrite = 1'b0;
    reg  [11:0] paddr = 12'd0;
    reg  [31:0] pwdata = 32'd0;
    wire [31:0] prdata;
    wire        pready, pslverr;
    reg         host_valid = 1'b0, host_is_param = 1'b0;
    reg  [6:0]  host_index = 7'd0;
    reg  [127:0] host_wdata = 128'd0;
    wire [83:0] desc_written, param_written;
    wire        param_all_valid;
    wire        disp_valid;
    reg         disp_ready = 1'b1;
    wire [7:0]  disp_node, disp_layer, disp_flags, disp_c, disp_param_idx;
    wire [3:0]  disp_op, disp_profile;
    wire        disp_src_arena, disp_dst_arena, disp_src_b_arena;
    wire [9:0]  disp_h, disp_w, disp_tile_count;
    wire [6:0]  disp_k;
    wire [4:0]  disp_g;
    wire [31:0] disp_param_w0, disp_param_w1, disp_param_w2, disp_param_w3;
    reg         node_done = 1'b0, node_fault = 1'b0;
    reg  [7:0]  ext_fault_code = 8'd0;
    reg         engine_progress = 1'b0;
    wire        wload_req;
    wire [7:0]  wload_layer, wload_param_idx;
    wire [9:0]  wload_row_base, wload_rows;
    reg         wload_done = 1'b0, wload_error = 1'b0;
    wire        weight_valid;
    reg         output_retired = 1'b1;
    reg         owner_grant = 1'b1, quiescent = 1'b1;
    wire        owner_req, owner_active;
    reg         dma_owner = 1'b0, output_pending = 1'b0;
    reg  [31:0] dma_status = 32'd0;
    reg         dma_done = 1'b0, dma_error = 1'b0, cam_frame = 1'b0, vid_shell = 1'b0, spool_event = 1'b0;
    wire        irq, irq_done, irq_fault, irq_watchdog;
    wire [7:0]  plic_irq;
    wire [14:0] fault_info;
    wire [7:0]  cur_node;
    wire [83:0] score_done, score_busy, score_fault;
    wire [31:0] owner_status, prog_base, param_base;
    wire [7:0]  prog_count, param_count;
    wire        busy;
    wire        job_start;
    wire [7:0]  job_start_node;
    wire [1:0]  job_model;
    wire [15:0] job_frame_id;
    wire [11:0] job_wrow_base;
    wire [19:0] job_wparam_base;
    wire [31:0] job_id;
    wire [12:0] disp_wrow_abs;
    wire [20:0] disp_wparam_off;
    wire        ctrl_soft_reset;

    eits_p10_sequencer #(.CLK_MHZ(CLK_MHZ)) u_dut (
        .clk(clk), .rst_n(rst_n), .psel(psel), .penable(penable), .pwrite(pwrite), .paddr(paddr),
        .pwdata(pwdata), .prdata(prdata), .pready(pready), .pslverr(pslverr),
        .host_valid(host_valid), .host_is_param(host_is_param), .host_index(host_index),
        .host_wdata(host_wdata), .desc_written(desc_written), .param_written(param_written),
        .param_all_valid(param_all_valid),
        .disp_valid(disp_valid), .disp_ready(disp_ready), .disp_node(disp_node), .disp_layer(disp_layer),
        .disp_op(disp_op), .disp_profile(disp_profile), .disp_flags(disp_flags),
        .disp_src_arena(disp_src_arena), .disp_dst_arena(disp_dst_arena),
        .disp_src_b_arena(disp_src_b_arena), .disp_c(disp_c), .disp_h(disp_h), .disp_w(disp_w),
        .disp_k(disp_k), .disp_g(disp_g), .disp_tile_count(disp_tile_count),
        .disp_param_idx(disp_param_idx), .disp_param_w0(disp_param_w0), .disp_param_w1(disp_param_w1),
        .disp_param_w2(disp_param_w2), .disp_param_w3(disp_param_w3),
        .node_done(node_done), .node_fault(node_fault), .ext_fault_code(ext_fault_code),
        .engine_progress(engine_progress),
        .wload_req(wload_req), .wload_layer(wload_layer), .wload_param_idx(wload_param_idx),
        .wload_row_base(wload_row_base), .wload_rows(wload_rows), .wload_done(wload_done),
        .wload_error(wload_error), .weight_valid(weight_valid), .output_retired(output_retired),
        .owner_grant(owner_grant), .quiescent(quiescent), .owner_req(owner_req),
        .owner_active(owner_active), .dma_owner(dma_owner), .output_pending(output_pending),
        .dma_status(dma_status), .dma_done(dma_done), .dma_error(dma_error), .cam_frame(cam_frame),
        .vid_shell(vid_shell), .spool_event(spool_event),
        .irq(irq), .irq_done(irq_done), .irq_fault(irq_fault), .irq_watchdog(irq_watchdog),
        .plic_irq(plic_irq), .fault_info(fault_info), .cur_node(cur_node), .score_done(score_done),
        .score_busy(score_busy), .score_fault(score_fault), .owner_status(owner_status),
        .prog_base(prog_base), .param_base(param_base), .prog_count(prog_count),
        .param_count(param_count), .busy(busy),
        .job_start(job_start), .job_start_node(job_start_node), .job_model(job_model),
        .job_frame_id(job_frame_id), .job_wrow_base(job_wrow_base),
        .job_wparam_base(job_wparam_base), .job_id(job_id), .disp_wrow_abs(disp_wrow_abs),
        .disp_wparam_off(disp_wparam_off), .ctrl_soft_reset(ctrl_soft_reset));

    // packed dispatch bus (LSB first: node, layer, op, profile, flags, sa, da, sb, c, h, w, k, g, tile,
    // param_idx, w0..w3, wrow_abs, wparam_off) = 255 bits
    wire [254:0] act_vec = {disp_wparam_off, disp_wrow_abs, disp_param_w3, disp_param_w2, disp_param_w1,
                            disp_param_w0, disp_param_idx, disp_tile_count, disp_g, disp_k, disp_w,
                            disp_h, disp_c, disp_src_b_arena, disp_dst_arena, disp_src_arena,
                            disp_flags, disp_profile, disp_op, disp_layer, disp_node};
    reg [8*10-1:0] fld_name [0:20];
    integer fld_lo [0:20];
    integer fld_w  [0:20];
    initial begin
        fld_name[0]  = "node";      fld_lo[0]  = 0;   fld_w[0]  = 8;
        fld_name[1]  = "layer";     fld_lo[1]  = 8;   fld_w[1]  = 8;
        fld_name[2]  = "op";        fld_lo[2]  = 16;  fld_w[2]  = 4;
        fld_name[3]  = "profile";   fld_lo[3]  = 20;  fld_w[3]  = 4;
        fld_name[4]  = "flags";     fld_lo[4]  = 24;  fld_w[4]  = 8;
        fld_name[5]  = "src_arena"; fld_lo[5]  = 32;  fld_w[5]  = 1;
        fld_name[6]  = "dst_arena"; fld_lo[6]  = 33;  fld_w[6]  = 1;
        fld_name[7]  = "src_b_ar";  fld_lo[7]  = 34;  fld_w[7]  = 1;
        fld_name[8]  = "C";         fld_lo[8]  = 35;  fld_w[8]  = 8;
        fld_name[9]  = "H";         fld_lo[9]  = 43;  fld_w[9]  = 10;
        fld_name[10] = "W";         fld_lo[10] = 53;  fld_w[10] = 10;
        fld_name[11] = "K";         fld_lo[11] = 63;  fld_w[11] = 7;
        fld_name[12] = "G";         fld_lo[12] = 70;  fld_w[12] = 5;
        fld_name[13] = "tiles";     fld_lo[13] = 75;  fld_w[13] = 10;
        fld_name[14] = "param_idx"; fld_lo[14] = 85;  fld_w[14] = 8;
        fld_name[15] = "pw0";       fld_lo[15] = 93;  fld_w[15] = 32;
        fld_name[16] = "pw1";       fld_lo[16] = 125; fld_w[16] = 32;
        fld_name[17] = "pw2";       fld_lo[17] = 157; fld_w[17] = 32;
        fld_name[18] = "pw3";       fld_lo[18] = 189; fld_w[18] = 32;
        fld_name[19] = "wrow_abs";  fld_lo[19] = 221; fld_w[19] = 13;
        fld_name[20] = "wparam_of"; fld_lo[20] = 234; fld_w[20] = 21;
    end

    // ------------------------------------------------------------------ check infrastructure
    integer checks = 0, errors = 0, warns = 0, observes = 0, err_prints = 0;
    integer tag_chk [0:T_NTAG-1];
    integer tag_err [0:T_NTAG-1];
    reg [8*34-1:0] tag_name [0:T_NTAG-1];
    integer cur_tag = 0;
    initial begin : TAGINIT
        integer i;
        for (i = 0; i < T_NTAG; i = i + 1) begin tag_chk[i] = 0; tag_err[i] = 0; end
        tag_name[T_GEN]    = "GEN  infrastructure";
        tag_name[T_REG]    = "REG  D3 register fields/readback";
        tag_name[T_LATCH]  = "LATCH CR07/CR10 latch at submit";
        tag_name[T_ABS]    = "ABS  CR10 absolute weight addr";
        tag_name[T_ENTRY]  = "ENTRY CR07 entry points/chain";
        tag_name[T_DISP]   = "DISP D1/D2 dispatch fields";
        tag_name[T_DONE]   = "DONE D11 done-bit rules";
        tag_name[T_SB]     = "SB   D3 SCOREBOARD layout/hold";
        tag_name[T_HOST]   = "HOST CR01 HOST_CTRL readback";
        tag_name[T_DEP]    = "DEP  D5 0x05 dependency";
        tag_name[T_START]  = "START D3 START_NODE range 0x01";
        tag_name[T_SHAPE]  = "SHAPE D1/D5 0x02 incl C>128";
        tag_name[T_CRC]    = "CRC  D1/D5 0x03";
        tag_name[T_DESC]   = "DESC D1/D5 0x01 op/profile/next";
        tag_name[T_WDOG]   = "WDOG D5 0x04 watchdog";
        tag_name[T_BUSY]   = "BUSY D3/D5 0x06 submit rules";
        tag_name[T_EXT]    = "EXT  D5 0x07..0x0B engine faults";
        tag_name[T_SRST]   = "SRST D3 SOFT_RESET recovery";
        tag_name[T_IRQ]    = "IRQ  D5 IRQ_STATUS/MASK/EN";
        tag_name[T_RAND]   = "RAND random job mix";
        tag_name[T_RELOAD] = "RELD R-EX-02 weight reload";
        tag_name[T_OWNER]  = "OWN  D3 STATUS/OWNER/epoch/tag";
        tag_name[T_APB]    = "APB  pready/pslverr/unlisted";
        tag_name[T_PORT]   = "PORT job_start/soft_reset ports";
        tag_name[T_BUNDLE] = "BNDL real 84-node bundle";
        tag_name[T_CYC]    = "CYC  CYCLES / free counter";
        tag_name[T_X]      = "X/Z  control outputs";
        tag_name[T_SCR]    = "SCR  script player";
    end

    reg fastfail = 1'b0;
    task fail_print(input integer tag, input [1023:0] msg);
        begin
            errors = errors + 1;
            tag_err[tag] = tag_err[tag] + 1;
            if (err_prints < 300) begin
                err_prints = err_prints + 1;
                $display("TB_P10_JOB: MISMATCH [%0s] t=%0d %0s", tag_name[tag], cyc, msg);
            end
            if (fastfail) begin
                $display("TB_P10_JOB: FAIL checks=%0d errors=%0d (fast-fail on the first mismatch)", checks, errors);
                $fatal(1, "TB_P10_JOB: FAIL fast");
            end
        end
    endtask

    task ck(input integer tag, input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            tag_chk[tag] = tag_chk[tag] + 1;
            if (cond !== 1'b1) fail_print(tag, msg);
        end
    endtask

    task ck_eq(input integer tag, input [255:0] got, input [255:0] exp, input [1023:0] msg);
        begin
            checks = checks + 1;
            tag_chk[tag] = tag_chk[tag] + 1;
            if (got !== exp) begin
                fail_print(tag, msg);
                if (err_prints < 300) $display("TB_P10_JOB:    got=%0h exp=%0h", got, exp);
            end
        end
    endtask

    task ck_eqm(input integer tag, input [255:0] got, input [255:0] exp, input [255:0] mask,
                input [1023:0] msg);
        begin
            checks = checks + 1;
            tag_chk[tag] = tag_chk[tag] + 1;
            if (((got ^ exp) & mask) !== 256'd0) begin
                fail_print(tag, msg);
                if (err_prints < 300) $display("TB_P10_JOB:    got=%0h exp=%0h mask=%0h", got, exp, mask);
            end
        end
    endtask

    task warn_soft(input [255:0] got, input [255:0] exp, input [255:0] mask, input [1023:0] msg);
        begin
            if (((got ^ exp) & mask) !== 256'd0) begin
                warns = warns + 1;
                if (warns < 60)
                    $display("TB_P10_JOB: WARN (Spec implies, does not state) t=%0d %0s got=%0h exp=%0h mask=%0h",
                             cyc, msg, got, exp, mask);
            end
        end
    endtask

    // ------------------------------------------------------------------ Spec helpers
    function [7:0] crc8_ref(input [119:0] d);          // Spec D.1 note 1: poly 0x07, init 0xFF, MSB first
        integer i;
        reg [7:0] c;
        reg b;
        begin
            c = 8'hFF;
            for (i = 119; i >= 0; i = i - 1) begin
                b = d[i] ^ c[7];
                c = {c[6:0], 1'b0};
                if (b) c = c ^ 8'h07;
            end
            crc8_ref = c;
        end
    endfunction

    function [127:0] pk_desc(input [7:0] node_id, input [7:0] layer, input [3:0] op, input [3:0] prof,
                             input [7:0] flags, input sa, input da, input [7:0] dep_a, input [7:0] dep_b,
                             input sb, input [7:0] pidx, input [7:0] c, input [9:0] h, input [9:0] w,
                             input [5:0] kf, input [3:0] g, input [9:0] tile, input [7:0] nxt);
        reg [127:0] d;
        begin
            d = {node_id, layer, op, prof, flags, sa, da, dep_a, dep_b, sb, pidx, 5'd0, c, h, w, kf, g,
                 tile, nxt, 8'd0};
            d[7:0] = crc8_ref(d[127:8]);
            pk_desc = d;
        end
    endfunction

    function [127:0] with_crc(input [127:0] d);
        begin
            with_crc = {d[127:8], crc8_ref(d[127:8])};
        end
    endfunction

    function [127:0] set_next(input [127:0] d, input [7:0] n);
        begin
            set_next = with_crc({d[127:16], n, 8'h00});
        end
    endfunction

    // synthetic default tables for the directed tests (same structure as the real bundle)
    function integer model_of(input integer n);
        begin
            model_of = (n < 47) ? 0 : (n < 60) ? 1 : (n < 72) ? 2 : 3;
        end
    endfunction
    function integer mfirst(input integer m);
        begin
            mfirst = (m == 0) ? 0 : (m == 1) ? 47 : (m == 2) ? 60 : 72;
        end
    endfunction
    function integer mlast(input integer m);
        begin
            mlast = (m == 0) ? 46 : (m == 1) ? 59 : (m == 2) ? 71 : 83;
        end
    endfunction

    function [127:0] dflt_desc(input integer n);
        integer m, first, last;
        reg [7:0] nxt, depa;
        begin
            m = model_of(n);
            first = mfirst(m);
            last = mlast(m);
            nxt  = (n == last) ? 8'hFF : n + 1;
            depa = (n == first) ? 8'hFF : n - 1;
            dflt_desc = pk_desc(n, n - first, n % 7, n % 8, (n * 37) & 255, n & 1, ~n & 1, depa, 8'hFF, 1'b0,
                                n, 1 + (n * 13) % 128, 1 + (n * 97) % 960, 1 + (n * 61) % 960, n % 64,
                                1 + n % 11, 1 + (n * 7) % 480, nxt);
        end
    endfunction

    function [127:0] dflt_param(input integer n);
        reg [9:0] wrb, rows;
        reg [11:0] pb;
        reg [31:0] pw0, pw1, pw3;
        begin
            wrb  = (n * 37) % 1024;
            rows = 1 + (n * 11) % 100;
            pb   = (n * 131) % 4096;
            pw0  = 32'hA5000000 + n * 7919;
            pw1  = 32'h5A000000 + n * 104729;
            pw3  = 32'hC3C30000 + n * 31;
            dflt_param = {pw3, pb, rows, wrb, pw1, pw0};
        end
    endfunction

    // ------------------------------------------------------------------ shadows of what was written
    reg [127:0] sh_d [0:83];
    reg [127:0] sh_p [0:83];
    reg [31:0]  sh_jobdesc = 32'd0, sh_wrow = 32'd0, sh_wparam = 32'd0, sh_ctrl = 32'd0;
    reg [31:0]  ctx_jd = 32'd0, ctx_wr = 32'd0, ctx_wp = 32'd0, ctx_id = 32'd0;

    function [254:0] exp_vec(input [7:0] idx);
        reg [127:0] d, p;
        reg [7:0]   pi;
        reg [31:0]  w2;
        reg [12:0]  wra;
        reg [20:0]  wpo;
        begin
            d  = sh_d[idx];
            pi = d[76:69];
            p  = (pi < 84) ? sh_p[pi] : 128'hx;
            w2 = p[95:64];
            wra = {1'b0, ctx_wr[11:0]} + {3'b000, w2[9:0]};
            wpo = {1'b0, ctx_wp[19:0]} + {5'b00000, w2[31:20], 4'b0000};
            exp_vec = {wpo, wra, p[127:96], p[95:64], p[63:32], p[31:0], pi, d[25:16], {1'b0, d[29:26]},
                       ({1'b0, d[35:30]} + 7'd1), d[45:36], d[55:46], d[63:56], d[77], d[94], d[95],
                       d[103:96], d[107:104], d[111:108], d[119:112], d[127:120]};
        end
    endfunction

    // ------------------------------------------------------------------ APB master (negedge driven)
    task apb_wr(input [11:0] a, input [31:0] d);
        begin
            @(negedge clk); psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = a; pwdata = d;
            @(negedge clk); penable = 1'b1;
            @(negedge clk); psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
            @(negedge clk);
        end
    endtask

    // back-to-back transfers: no idle cycle after the access phase
    task apb_wr_b2b(input [11:0] a, input [31:0] d);
        begin
            @(negedge clk); psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = a; pwdata = d;
            @(negedge clk); penable = 1'b1;
            @(negedge clk); penable = 1'b0;      // psel stays high: next setup phase may follow at once
        end
    endtask

    task apb_idle;
        begin
            psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
            @(negedge clk);
        end
    endtask

    // two writes with `gap` idle cycles between the transfers (gap = 0: PSEL stays high, second SETUP right after the first ACCESS)
    task apb_wr2(input [11:0] a1, input [31:0] d1, input integer gap, input [11:0] a2, input [31:0] d2);
        integer g;
        begin
            @(negedge clk); psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = a1; pwdata = d1;
            @(negedge clk); penable = 1'b1;
            if (gap == 0) begin
                @(negedge clk); penable = 1'b0; paddr = a2; pwdata = d2;
            end else begin
                @(negedge clk); psel = 1'b0; penable = 1'b0;
                for (g = 1; g < gap; g = g + 1) @(negedge clk);
                @(negedge clk); psel = 1'b1; penable = 1'b0; pwrite = 1'b1; paddr = a2; pwdata = d2;
            end
            @(negedge clk); penable = 1'b1;
            @(negedge clk); psel = 1'b0; penable = 1'b0; pwrite = 1'b0;
            @(negedge clk);
        end
    endtask

    task apb_rd(input [11:0] a, output [31:0] d);
        begin
            @(negedge clk); psel = 1'b1; penable = 1'b0; pwrite = 1'b0; paddr = a;
            @(negedge clk); penable = 1'b1; #1 d = prdata;
            @(negedge clk); psel = 1'b0; penable = 1'b0;
            @(negedge clk);
        end
    endtask

    task tick(input integer n);
        begin
            repeat (n) @(posedge clk);
            #1;
        end
    endtask

    // register write with shadow bookkeeping
    task wreg(input [11:0] a, input [31:0] d);
        begin
            apb_wr(a, d);
            if (a == A_JOB_DESC) sh_jobdesc = d;
            if (a == A_WROW)     sh_wrow = d;
            if (a == A_WPARAM)   sh_wparam = d;
            if (a == A_CTRL)     sh_ctrl = d;
        end
    endtask

    // table writes: legacy host port (one word per cycle, back to back) and the CR-P0-01 APB window
    task host_put(input is_p, input [6:0] idx, input [127:0] d);
        begin
            if (is_p) sh_p[idx] = d; else sh_d[idx] = d;
            @(negedge clk); host_valid = 1'b1; host_is_param = is_p; host_index = idx; host_wdata = d;
            @(negedge clk); host_valid = 1'b0;
        end
    endtask

    task hw_put(input is_p, input [6:0] idx, input [127:0] d);
        begin
            if (is_p) sh_p[idx] = d; else sh_d[idx] = d;
            apb_wr(A_HOST_IDX, {23'd0, 1'b0, is_p, idx});
            apb_wr(A_HOST_DATA, d[31:0]);
            apb_wr(A_HOST_DATA, d[63:32]);
            apb_wr(A_HOST_DATA, d[95:64]);
            apb_wr(A_HOST_DATA, d[127:96]);
        end
    endtask

    task load_default_tables;
        integer i;
        begin
            for (i = 0; i < 84; i = i + 1) host_put(1'b0, i, dflt_desc(i));
            for (i = 0; i < 84; i = i + 1) host_put(1'b1, i, dflt_param(i));
            @(negedge clk);
        end
    endtask

    // ------------------------------------------------------------------ script memories
    reg [31:0] scr [0:SCR_WORDS-1];
    reg [31:0] trc [0:TRC_WORDS-1];
    reg [31:0] cntw [0:1];

    // ------------------------------------------------------------------ environment configuration
    integer cfg_rdy_mode = 0, cfg_rdy_dly = 0, cfg_nd_dly = 4, cfg_ret_mode = 0, cfg_ret_dly = 2;
    integer cfg_ep_period = 0, cfg_ep_count = 0, cfg_own_mode = 0, cfg_own_dly = 1, cfg_q_mode = 0;
    integer cfg_q_dly = 2, cfg_wl_dly = 1, cfg_inj_k = -1, cfg_inj_dly = 3, cfg_inj_code = 0;
    integer cfg_wlerr_k = -1, cfg_wlerr_dly = 1, cfg_hang_kind = 0, cfg_hang_k = -1;

    // environment / monitor state
    reg          env_kill = 1'b0;
    integer      env_kill_until = -1;
    integer      hs_idx = 0, hs_pend = 0, hs_cyc = 0;
    reg  [254:0] hs_dpv = 255'd0;
    reg  [83:0]  hs_sd = 84'd0;
    reg  [7:0]   hs_cur = 8'd0;
    reg          hs_wl_eff = 1'b0;
    reg  [7:0]   hs_node_last = 8'd0;
    integer      nd_due = -1, ret_due = -1, inj_due = -1, wl_due = -1, wlerr_due = -1, q_due = -1;
    integer      own_due = -1, rdy_due = -1, ep_due = -1, ep_left = 0;
    reg          own_lvl = 1'b0, q_lvl = 1'b1, own_arm = 1'b0, oact_p = 1'b0;
    integer      wl_cnt_node = 0, wl_req_total = 0;
    reg          wl_pending_reg = 1'b0, wl_eff_p = 1'b0, wl_eff_now = 1'b0;
    reg          valid_p = 1'b0;
    reg  [254:0] dpv_p = 255'd0;
    reg  [83:0]  sd_p = 84'd0, cum_done = 84'd0, model_done = 84'd0;
    reg  [7:0]   cn_p1 = 8'd0, cn_p2 = 8'd0, cn_p3 = 8'd0;
    integer      nd_fire_cyc = 0, ep_last_cyc = 0;
    reg          ctx_bad = 1'b0, pay_bad = 1'b0;
    reg          nd_sent = 1'b0, ret_since_nd = 1'b0, js_d1 = 1'b0, ctx_live = 1'b0, ctx_skip = 1'b0;
    integer      commit_wait = 0, js_cnt = 0, sr_cnt = 0, sr_exp = 0, x_prints = 0, apb_viol = 0;
    reg          mon_en = 1'b0, job_active = 1'b0;
    integer      mon_trace_en = 0, tr_off = 0, tr_len = 0, soft_until = -1;
    integer      first_fault_cyc = -1;
    reg          fi_seen = 1'b0, fi_nz_p = 1'b0;
    reg verbose_g = 1'b0;
    integer obs_unk_clr = 0, obs_unk_stale = 0, obs_cur_cases = 0;
    integer trace_from = -1, trace_to = -1;
    reg ret_dbg_p = 0, busy_dbg_p = 0; reg [14:0] fi_dbg_p = 0;
    reg [83:0] trc_sb_p = 0;
    integer cur_rec = 0;

    // ------------------------------------------------------------------ environment tasks
    task env_job_begin;
        begin
            hs_idx = 0; hs_pend = 0; wl_cnt_node = 0; wl_pending_reg = 1'b0;
            nd_due = -1; ret_due = -1; inj_due = -1; wl_due = -1; wlerr_due = -1; q_due = -1;
            own_due = -1; rdy_due = -1; ep_due = -1; ep_left = 0; own_lvl = 1'b0; own_arm = 1'b0;
            q_lvl = 1'b1; nd_sent = 1'b0; ret_since_nd = 1'b0; commit_wait = 0;
            cum_done = model_done; first_fault_cyc = -1; fi_seen = 1'b0; pay_bad = 1'b0;
            ext_fault_code = 8'd0;
            output_retired = 1'b1;
        end
    endtask

    task env_defaults;
        begin
            cfg_rdy_mode = 0; cfg_rdy_dly = 0; cfg_nd_dly = 4; cfg_ret_mode = 0; cfg_ret_dly = 2;
            cfg_ep_period = 0; cfg_ep_count = 0; cfg_own_mode = 0; cfg_own_dly = 1; cfg_q_mode = 0;
            cfg_q_dly = 2; cfg_wl_dly = 1; cfg_inj_k = -1; cfg_inj_dly = 3; cfg_inj_code = 0;
            cfg_wlerr_k = -1; cfg_wlerr_dly = 1; cfg_hang_kind = 0; cfg_hang_k = -1;
        end
    endtask

    // compare the packed dispatch bus captured at the handshake with the Spec decode of the shadow tables
    task cmp_disp(input [7:0] en);
        reg [254:0] ev, fa, fe;
        integer i;
        begin
            ev = exp_vec(en);
            checks = checks + 1;
            tag_chk[T_DISP] = tag_chk[T_DISP] + 1;
            if (ev !== hs_dpv) begin
                fail_print(T_DISP, "dispatch fields differ from the descriptor / parameter row (Spec D.1/D.2)");
                for (i = 0; i < 21; i = i + 1) begin
                    fa = (hs_dpv >> fld_lo[i]) & ((255'd1 << fld_w[i]) - 255'd1);
                    fe = (ev >> fld_lo[i]) & ((255'd1 << fld_w[i]) - 255'd1);
                    if (fa !== fe && err_prints < 300)
                        $display("TB_P10_JOB:    node %0d field %0s got=%0h exp=%0h", en, fld_name[i], fa, fe);
                end
            end
            // absolute weight addressing split out so a failure points at CR-P0-10
            checks = checks + 1;
            tag_chk[T_ABS] = tag_chk[T_ABS] + 1;
            if (ev[254:221] !== hs_dpv[254:221])
                fail_print(T_ABS, "disp_wrow_abs / disp_wparam_off differ from WROW_BASE/WPARAM_BASE + node fields (D.3)");
        end
    endtask

    task chk_wload_fields;
        reg [7:0] en;
        reg [127:0] d, p;
        reg [9:0] tw;
        begin
            if (mon_trace_en == 1 && hs_idx < tr_len) begin
                tw = trc[tr_off + hs_idx];
                en = tw[7:0];
            end else en = cur_node;
            if (mon_trace_en != 0 && en < 84) begin
                d = sh_d[en];
                p = sh_p[d[76:69]];
                ck(T_RELOAD, wload_layer === d[119:112], "wload_layer = descriptor layer_id");
                ck(T_RELOAD, wload_row_base === p[73:64], "wload_row_base = parameter weight_row_base");
                ck(T_RELOAD, wload_rows === p[83:74], "wload_rows = parameter weight_rows");
                ck(T_RELOAD, wload_param_idx === d[76:69], "wload_param_idx = descriptor param_idx");
            end
        end
    endtask

    task classify_handshake;
        integer k;
        reg [7:0] en;
        reg [9:0] tw;
        reg [83:0] exp_sd;
        begin
            k = hs_idx;
            hs_idx = hs_idx + 1;
            hs_node_last = hs_dpv[7:0];
            tw = 10'd0;
            en = hs_dpv[7:0];
            if (mon_trace_en == 1) begin
                if (k >= tr_len) begin
                    ck(T_ENTRY, 1'b0, "dispatch handshake beyond the expected chain (extra node executed)");
                    en = 8'hFF;
                end else begin
                    tw = trc[tr_off + k];
                    en = tw[7:0];
                end
            end
            if (mon_trace_en != 0 && en != 8'hFF) begin
                ck_eq(T_ENTRY, hs_dpv[7:0], en, "dispatched node follows the next_node chain from START_NODE");
                ck_eq(T_ENTRY, hs_cur, en, "CUR_NODE equals the node being dispatched");
                cmp_disp(en);
                ck(T_RELOAD, hs_wl_eff === 1'b0, "dispatch must not complete while a weight reload is pending");
                ck(T_ENTRY, busy === 1'b1, "busy while a node executes");
                if (mon_trace_en == 1) begin
                    if (tw[9:8] == 2'd0)
                        ck(T_RELOAD, wl_cnt_node == 0, "no weight reload when the layer is unchanged (R-EX-02)");
                    if (tw[9:8] == 2'd1)
                        ck(T_RELOAD, wl_cnt_node == 1, "exactly one weight reload for a new layer (R-EX-02)");
                    exp_sd = cum_done & ~(84'd1 << en);
                    ck_eq(T_DONE, hs_sd, exp_sd,
                          "scoreboard at dispatch: current node cleared, finished nodes set, all others untouched");
                    cum_done = cum_done | (84'd1 << en);
                end
                if (cfg_nd_dly >= 3 && cfg_hang_kind != 1 && cfg_inj_k != k)
                    ck_eq(T_SB, score_busy, 84'd1 << en, "score_busy marks exactly the executing node");
            end
            // node_done / fault / retire scheduling
            nd_sent = 1'b0;
            ret_since_nd = 1'b0;
            commit_wait = 0;
            wl_cnt_node = 0;
            if (cfg_hang_kind == 1 && cfg_hang_k == k) nd_due = -1;
            else if (cfg_inj_k == k) begin inj_due = cyc + cfg_inj_dly; nd_due = -1; end
            else if (cfg_nd_dly > 0) nd_due = cyc + cfg_nd_dly;
            else nd_due = -1;
            if (cfg_ret_mode != 0 || (cfg_hang_kind == 2 && cfg_hang_k == k)) begin
                output_retired <= 1'b0;
                if (cfg_ret_mode == 2 || (cfg_hang_kind == 2 && cfg_hang_k == k)) ret_due = -1;
                else ret_due = cyc + cfg_ret_dly;
            end
            if (cfg_q_mode == 1) begin
                q_lvl = 1'b0;
                q_due = cyc + cfg_nd_dly + cfg_q_dly + 1;
            end
            own_lvl = 1'b0;
            own_arm = 1'b0;
            if (cfg_ep_period > 0) begin
                ep_left = (cfg_ep_count > 0) ? cfg_ep_count : 1000000;
                ep_due = cyc + cfg_ep_period;
            end
        end
    endtask

    // ------------------------------------------------------------------ environment + monitors
    always @(posedge clk) begin : ENV
        reg gnt_n, q_n;
        reg [83:0] chg, allow, rise, fall;
        // pulse defaults
        node_done       <= 1'b0;
        node_fault      <= 1'b0;
        wload_done      <= 1'b0;
        wload_error     <= 1'b0;
        engine_progress <= 1'b0;
        if (env_kill_until >= 0 && cyc >= env_kill_until) begin
            env_kill = 1'b0;
            env_kill_until = -1;
        end
        if (!rst_n || env_kill) begin
            nd_due = -1; ret_due = -1; inj_due = -1; wl_due = -1; wlerr_due = -1; q_due = -1;
            own_due = -1; rdy_due = -1; ep_due = -1; ep_left = 0; hs_pend = 0; own_arm = 1'b0;
            own_lvl = 1'b0; q_lvl = 1'b1; wl_pending_reg = 1'b0; nd_sent = 1'b0; ret_since_nd = 1'b0;
            disp_ready     <= 1'b0;
            owner_grant    <= 1'b0;
            quiescent      <= 1'b1;
            output_retired <= 1'b1;
        end else begin
            // ---- weight reload requests
            if (wload_req === 1'b1) begin
                wl_cnt_node = wl_cnt_node + 1;
                wl_req_total = wl_req_total + 1;
                chk_wload_fields;
                if (cfg_wlerr_k == hs_idx) wlerr_due = cyc + cfg_wlerr_dly;
                else if (cfg_hang_kind == 3 && cfg_hang_k == hs_idx) wl_due = -1;
                else wl_due = cyc + cfg_wl_dly;
            end
            wl_eff_now = (wl_pending_reg === 1'b1 || wload_req === 1'b1) && (wload_done !== 1'b1);
            if (wload_req === 1'b1) wl_pending_reg = 1'b1;
            if (wload_done === 1'b1) wl_pending_reg = 1'b0;
            // ---- handshake detection: disp_valid falling without a fault = the CSR accepted the dispatch
            if (disp_valid !== 1'b1 && valid_p === 1'b1 && hs_pend == 0) begin
                hs_pend = 3; hs_dpv = dpv_p; hs_sd = sd_p; hs_cur = cn_p1; hs_wl_eff = wl_eff_p;
                hs_cyc = cyc - 1;
            end
            if (hs_pend > 0) begin
                if (fault_info[7:0] !== 8'h00) hs_pend = 0;        // valid dropped because of a fault
                else begin
                    hs_pend = hs_pend - 1;
                    if (hs_pend == 0) classify_handshake;
                end
            end
            // ---- timers -> pulses
            if (nd_due >= 0 && cyc + 1 >= nd_due) begin
                node_done <= 1'b1; nd_due = -1; nd_sent = 1'b1; nd_fire_cyc = cyc; ep_left = 0;
            end
            if (nd_sent && cyc > nd_fire_cyc && output_retired === 1'b1) ret_since_nd = 1'b1;
            if (ret_due >= 0 && cyc + 1 >= ret_due) begin output_retired <= 1'b1; ret_due = -1; end
            if (inj_due >= 0 && cyc + 1 >= inj_due) begin
                node_fault <= 1'b1; ext_fault_code <= cfg_inj_code[7:0]; inj_due = -1; ep_left = 0;
            end
            if (wl_due >= 0 && cyc + 1 >= wl_due) begin wload_done <= 1'b1; wl_due = -1; end
            if (wlerr_due >= 0 && cyc + 1 >= wlerr_due) begin wload_error <= 1'b1; wlerr_due = -1; end
            if (ep_left > 0 && ep_due >= 0 && cyc + 1 >= ep_due) begin
                engine_progress <= 1'b1; ep_left = ep_left - 1; ep_due = cyc + cfg_ep_period;
            end
            if (q_due >= 0 && cyc + 1 >= q_due) begin q_lvl = 1'b1; q_due = -1; end
            // ---- owner grant / quiescence
            if ((owner_req === 1'b1 || (owner_active === 1'b1 && oact_p !== 1'b1)) && !own_arm) begin
                own_arm = 1'b1; own_due = cyc + cfg_own_dly;
            end
            if (own_arm && own_due >= 0 && cyc + 1 >= own_due) own_lvl = 1'b1;
            case (cfg_own_mode)
                0: gnt_n = 1'b1;
                1: gnt_n = own_lvl;
                default: gnt_n = 1'b0;
            endcase
            if (cfg_hang_kind == 4 && hs_idx == cfg_hang_k) gnt_n = 1'b0;
            owner_grant <= gnt_n;
            case (cfg_q_mode)
                0: q_n = 1'b1;
                1: q_n = q_lvl;
                default: q_n = 1'b0;
            endcase
            if (cfg_hang_kind == 5 && hs_idx == cfg_hang_k) q_n = 1'b0;
            quiescent <= q_n;
            // ---- dispatch ready
            if (cfg_rdy_mode == 0) disp_ready <= 1'b1;
            else begin
                if (disp_valid === 1'b1 && valid_p !== 1'b1) rdy_due = cyc + cfg_rdy_dly;
                if (valid_p === 1'b1 && disp_valid !== 1'b1) begin disp_ready <= 1'b0; rdy_due = -1; end
                else if (disp_valid === 1'b1 && rdy_due >= 0 && cyc + 1 >= rdy_due) disp_ready <= 1'b1;
            end
        end

        // ================= monitors (same sample as the environment) =================
        if (job_start === 1'b1) js_cnt = js_cnt + 1;
        if (engine_progress === 1'b1) ep_last_cyc = cyc;
        if (ctrl_soft_reset === 1'b1) sr_cnt = sr_cnt + 1;
        if (rst_n && mon_en) begin
            // APB protocol (Spec D.3: pready = 1, pslverr = 0)
            if (pready !== 1'b1 || pslverr !== 1'b0) begin
                apb_viol = apb_viol + 1;
                if (apb_viol < 4) ck(T_APB, 1'b0, "pready must be 1 and pslverr 0 at all times");
            end
            // X/Z on the control and status outputs
            if ((^{fault_info, score_done, score_busy, score_fault, plic_irq, irq, busy, disp_valid,
                   cur_node, owner_status, weight_valid, job_start, ctrl_soft_reset, irq_done, irq_fault,
                   irq_watchdog}) === 1'bx) begin
                x_prints = x_prints + 1;
                if (x_prints < 6) ck(T_X, 1'b0, "X/Z on a control or status output");
            end
            // scoreboard bit rules (Spec D.11): a bit may only change for the node the job is on
            chg = score_done ^ sd_p;
            if (chg !== 84'd0 && cyc > soft_until) begin
                allow = 84'd0;
                if (cur_node < 84) allow[cur_node] = 1'b1;
                if (cn_p1 < 84) allow[cn_p1] = 1'b1;
                if (cn_p2 < 84) allow[cn_p2] = 1'b1;
                if (cn_p3 < 84) allow[cn_p3] = 1'b1;
                rise = chg & score_done;
                fall = chg & ~score_done;
                ck(T_DONE, (chg & ~allow) === 84'd0,
                   "scoreboard bit changed for a node the job is not on (D.11: bits outside the chain untouched)");
                if (rise !== 84'd0)
                    ck(T_DONE, nd_sent && ret_since_nd && !fi_nz_p &&
                               hs_node_last < 84 && rise === (84'd1 << hs_node_last),
                       "done bit set only at COMMIT of the dispatched node after node_done and output_retired");
                if (fall !== 84'd0)
                    ck(T_DONE, job_active, "done bit cleared outside a running job");
            end
            if (nd_sent && ret_since_nd && job_active && fault_info[7:0] === 8'h00 && hs_node_last < 84 &&
                score_done[hs_node_last] === 1'b0) commit_wait = commit_wait + 1;
            else commit_wait = 0;
            if (commit_wait == 24)
                ck(T_DONE, 1'b0, "done bit not set within 24 cycles after node_done and output_retired (COMMIT stuck)");
            // dispatch payload stable while disp_valid is held
            if (valid_p === 1'b1 && disp_valid === 1'b1 && act_vec[220:0] !== dpv_p[220:0] && job_active && !pay_bad) begin
                pay_bad = 1'b1;
                ck(T_DISP, 1'b0, "dispatch payload changed while disp_valid was high");
            end
            // job context ports (CR-P0-07/10): latched at submit, stable until the next accepted submit
            if (js_d1 === 1'b1 && !ctx_skip) begin
                ctx_live = 1'b1;
                ck(T_LATCH, job_start_node === ctx_jd[7:0] && job_model === ctx_jd[9:8] &&
                            job_frame_id === ctx_jd[31:16],
                   "JOB_DESC latched at JOB_SUBMIT (START_NODE / MODEL / FRAME_ID ports)");
                ck(T_LATCH, job_wrow_base === ctx_wr[11:0] && job_wparam_base === ctx_wp[19:0],
                   "WROW_BASE / WPARAM_BASE latched at JOB_SUBMIT");
                ck(T_LATCH, job_id === ctx_id, "job_id = JOB_SUBMIT code");
            end
            if (ctx_live && !ctx_skip && !ctx_bad &&
                (job_start_node !== ctx_jd[7:0] || job_model !== ctx_jd[9:8] || job_frame_id !== ctx_jd[31:16] ||
                 job_wrow_base !== ctx_wr[11:0] || job_wparam_base !== ctx_wp[19:0])) begin
                ctx_bad = 1'b1;
                ck(T_LATCH, 1'b0, "job context changed after the submit that latched it");
                $display("TB_P10_JOB:    ports start=%0d model=%0d frame=%h wrow=%h wparam=%h | expected start=%0d model=%0d frame=%h wrow=%h wparam=%h",
                         job_start_node, job_model, job_frame_id, job_wrow_base, job_wparam_base,
                         ctx_jd[7:0], ctx_jd[9:8], ctx_jd[31:16], ctx_wr[11:0], ctx_wp[19:0]);
            end
            if (fault_info[7:0] !== 8'h00 && !fi_seen) begin
                fi_seen = 1'b1;
                first_fault_cyc = cyc;
            end
        end
        // ---- optional debug trace window (+TRACE_FROM / +TRACE_TO, in cycles)
        if (trace_from >= 0 && cyc >= trace_from && cyc <= trace_to) begin
            if (disp_valid !== valid_p || node_done || output_retired !== ret_dbg_p || wload_req || wload_done ||
                score_done !== sd_p || cur_node !== cn_p1 || busy !== busy_dbg_p || owner_req || job_start ||
                fault_info !== fi_dbg_p || score_busy !== trc_sb_p)
                $display("DBG t=%0d dv=%b rdy=%b dnode=%0d cur=%0d nd=%b nf=%b ret=%b wreq=%b wdone=%b busy=%b oreq=%b gnt=%b q=%b fi=%h sd[83:72]=%h sd[11:0]=%h sb=%b hs_idx=%0d",
                         cyc, disp_valid, disp_ready, disp_node, cur_node, node_done, node_fault, output_retired,
                         wload_req, wload_done, busy, owner_req, owner_grant, quiescent, fault_info,
                         score_done[83:72], score_done[11:0], |score_busy, hs_idx);
        end
        ret_dbg_p <= output_retired; busy_dbg_p <= busy; fi_dbg_p <= fault_info; trc_sb_p <= score_busy;
        // history
        js_d1  <= job_start;
        oact_p <= owner_active;
        valid_p <= disp_valid;
        dpv_p  <= act_vec;
        sd_p   <= score_done;
        cn_p3  <= cn_p2;
        cn_p2  <= cn_p1;
        cn_p1  <= cur_node;
        wl_eff_p <= wl_eff_now;
        fi_nz_p <= (fault_info[7:0] !== 8'h00);
    end

    // ------------------------------------------------------------------ SOFT_RESET sequence and clean-state check
    task soft_reset_seq(input integer gap);
        begin
            env_kill = 1'b1;
            env_kill_until = cyc + 20;
            soft_until = cyc + 60;
            sr_exp = sr_exp + 1;
            apb_wr(A_CTRL, 32'h0000_0007);
            sh_ctrl = 32'h0000_0005;
            tick(gap);
        end
    endtask

    task check_clean(input integer tag);
        reg [31:0] a, b, c, d;
        begin
            ck(tag, busy === 1'b0, "busy low after SOFT_RESET");
            ck(tag, disp_valid === 1'b0, "no dispatch pending after SOFT_RESET");
            ck(tag, fault_info === 15'd0, "FAULT_INFO cleared by SOFT_RESET (D.3)");
            ck(tag, score_done === 84'd0, "scoreboard cleared by SOFT_RESET (D.3)");
            apb_rd(A_SB0, a); apb_rd(A_SB1, b); apb_rd(A_SB2, c); apb_rd(A_STATUS, d);
            ck_eq(tag, {c[19:0], b, a}, 84'd0, "SCOREBOARD0..2 read 0 after SOFT_RESET");
            ck(tag, c[31:20] === 12'd0, "SCOREBOARD2 busy/fault fields clear after SOFT_RESET");
            ck(tag, d[5] === 1'b0 && d[0] === 1'b0, "STATUS BUSY and GUARD_FAILED clear after SOFT_RESET");
        end
    endtask

    // ------------------------------------------------------------------ one job from a script record
    task do_submit(input integer base, input integer suite_kind);
        reg [31:0] jid, w9, w10, w11;
        integer kind, tmo, n, jt, cause_exp, js_before, t_sub, dur, ep0, ep1, i_obs;
        reg ended, saw_busy, start_rej;
        integer busy_lo;
        reg [14:0] fi_exp, fi_mask, fs_val, fs_mask;
        reg [83:0] done_exp, done_known, done_bef;
        reg [31:0] rd_fi, rd_ist, rd_did, rd_st, rd_sb0, rd_sb1, rd_sb2, rd_cur, rd_os0, rd_os1, rd_cyc;
        begin
            jid = scr[base + 1];
            kind = scr[base + 2];
            fi_exp = scr[base + 3]; fi_mask = scr[base + 4]; fs_val = scr[base + 5]; fs_mask = scr[base + 6];
            tr_off = scr[base + 7]; tr_len = scr[base + 8];
            w9 = scr[base + 9]; w10 = scr[base + 10]; w11 = scr[base + 11];
            start_rej = w11[0];
            done_exp = {scr[base + 14][19:0], scr[base + 13], scr[base + 12]};
            done_known = {scr[base + 17][19:0], scr[base + 16], scr[base + 15]};
            done_bef = {scr[base + 20][19:0], scr[base + 19], scr[base + 18]};
            tmo = scr[base + 21];
            cause_exp = fi_exp[7:0];
            // coverage tag of this job
            if (suite_kind == 3) jt = T_BUNDLE;
            else if (suite_kind == 2) jt = T_RAND;
            else if (kind == 1) begin
                if (start_rej) jt = T_START;
                else case (cause_exp)
                    1: jt = T_DESC;
                    2: jt = T_SHAPE;
                    3: jt = T_CRC;
                    4: jt = T_WDOG;
                    5: jt = T_DEP;
                    6: jt = T_BUSY;
                    default: jt = T_EXT;
                endcase
            end else jt = T_ENTRY;
            if (verbose_g) $display("TB_P10_JOB: t=%0d rec=%0d SUBMIT id=%h kind=%0d trace=%0d start_rej=%0d", cyc, cur_rec, jid, kind, tr_len, start_rej);
            apb_rd(A_OWNER, rd_os0);
            model_done = done_bef;
            mon_trace_en = 1;
            env_job_begin;
            ctx_jd = sh_jobdesc; ctx_wr = sh_wrow; ctx_wp = sh_wparam; ctx_id = jid;
            ctx_live = 1'b0; ctx_skip = start_rej; ctx_bad = 1'b0;
            js_before = js_cnt;
            job_active = 1'b1;
            t_sub = cyc;
            apb_wr(A_SUBMIT, jid);
            ended = 1'b0; saw_busy = 1'b0; busy_lo = 0; n = 0; dur = 0;
            if (kind == 2) begin
                tick(260);
                ended = 1'b1;
            end else begin
                while (!ended && n < tmo) begin
                    tick(1);
                    n = n + 1;
                    if (busy === 1'b1) begin saw_busy = 1'b1; busy_lo = 0; end
                    else busy_lo = busy_lo + 1;
                    if (fault_info[7:0] !== 8'h00) ended = 1'b1;
                    else if (saw_busy && busy_lo >= 12) ended = 1'b1;
                end
                dur = cyc - 11 - (t_sub + 3);
                if (!ended) begin
                    ck(jt, 1'b0, "job did not finish within the timeout (hang): neither DONE nor FAULT");
                end
            end
            tick(24);
            apb_rd(A_FAULT, rd_fi); apb_rd(A_IRQ_ST, rd_ist); apb_rd(A_DONE_ID, rd_did);
            apb_rd(A_STATUS, rd_st); apb_rd(A_SB0, rd_sb0); apb_rd(A_SB1, rd_sb1); apb_rd(A_SB2, rd_sb2);
            apb_rd(A_CUR, rd_cur); apb_rd(A_OWNER, rd_os1); apb_rd(A_CYCLES, rd_cyc);
            // ----- observation: done bit of a node that faulted before it was dispatched (Spec D.11 silent)
            if (kind == 1) begin
                for (i_obs = 0; i_obs < 84; i_obs = i_obs + 1)
                    if (!done_known[i_obs] && done_bef[i_obs]) begin
                        if ({rd_sb2[19:0], rd_sb1, rd_sb0} >> i_obs & 84'd1) obs_unk_stale = obs_unk_stale + 1;
                        else obs_unk_clr = obs_unk_clr + 1;
                    end
            end
            // ----- trace
            ck_eq(jt, hs_idx, tr_len, "number of dispatch handshakes equals the expected chain length");
            // ----- scoreboard
            ck_eqm(T_DONE, {rd_sb2[19:0], rd_sb1, rd_sb0}, done_exp, done_known,
                   "scoreboard after the job (D.11: cleared at start, set at COMMIT, others untouched)");
            ck_eq(T_SB, score_done, {rd_sb2[19:0], rd_sb1, rd_sb0}, "SCOREBOARD0..2 read-back equals the done vector");
            ck(T_SB, rd_sb2[31:30] === 2'b00, "SCOREBOARD2[31:30] read 0");
            ck(T_SB, rd_sb2[28] === (rd_sb2[27:20] != 8'd0), "SCOREBOARD2 busy_any equals (busy_count != 0)");
            ck(T_SB, rd_sb2[27:20] <= 8'd1, "SCOREBOARD2 busy_count <= 1 (one node at a time)");
            ck(T_OWNER, rd_os1[31:24] === 8'd0, "OWNER_STATUS[31:24] reserved read 0");
            ck(T_OWNER, rd_st[4] === 1'b0, "STATUS.TEMPORAL_CLOSED reads 0 (Spec D.3: fixed 0)");
            ck(T_OWNER, rd_os1[7] === rd_sb2[28], "OWNER_STATUS.busy_any equals SCOREBOARD2.busy_any");
            ck(T_OWNER, rd_os1[8] === rd_sb2[29], "OWNER_STATUS.fault_any equals SCOREBOARD2.fault_any");
            if (kind == 0) begin
                ck(jt, rd_fi[14:0] === 15'd0, "no fault expected");
                ck(jt, rd_ist[0] === 1'b1 && rd_ist[1] === 1'b0 && rd_ist[6] === 1'b0,
                   "IRQ_STATUS: JOB_DONE set, FAULT and WATCHDOG clear");
                ck_eq(jt, rd_did, jid, "JOB_DONE_ID = job code");
                ck(T_OWNER, rd_st[7] === 1'b1 && rd_st[0] === 1'b0 && rd_st[5] === 1'b0,
                   "STATUS after DONE: DONE=1 BUSY=0 GUARD_FAILED=0");
                ck(T_OWNER, rd_st[3] === weight_valid, "STATUS.WEIGHT_OWNED = weight_valid (Spec D.3)");
                ck(T_SB, rd_sb2[29:28] === 2'b00, "no busy / fault in SCOREBOARD2 after DONE");
                ck(T_IRQ, plic_irq[0] === 1'b1 && irq === sh_ctrl[2], "JOB_DONE interrupt asserted (PLIC source 4; merged irq gated by CTRL.IRQ_EN)");
                ck(T_CYC, (rd_cyc[31:0] + 24 >= dur) && (rd_cyc[31:0] <= dur + 8) && rd_cyc != 0,
                   "CYCLES = cycles of the job just finished");
                if (rd_cyc + 24 < dur || rd_cyc > dur + 8)
                    $display("TB_P10_JOB:    CYCLES=%0d measured=%0d", rd_cyc, dur);
            end else if (kind == 1) begin
                ck_eqm(jt, rd_fi, fi_exp, fi_mask, "FAULT_INFO cause / slot (and source / type where the Spec fixes them)");
                warn_soft(rd_fi, fs_val, fs_mask, "FAULT_INFO source/type of a cause whose emitter is not a CSR block");
                ck(jt, rd_fi[7:0] !== 8'h00, "a fault was expected");
                ck(jt, rd_ist[1] === 1'b1 && rd_ist[0] === 1'b0, "IRQ_STATUS: FAULT set, JOB_DONE clear");
                ck(T_WDOG, rd_ist[6] === (cause_exp == 4), "IRQ_STATUS[6] WATCHDOG only for cause 0x04");
                ck(T_IRQ, plic_irq[1] === 1'b1 && irq === sh_ctrl[2], "fault interrupt asserted (PLIC source 5; merged irq gated by CTRL.IRQ_EN)");
                if (cause_exp == 4)
                    ck(T_WDOG, plic_irq[6] === 1'b1 && irq_watchdog === 1'b1, "watchdog interrupt asserted (PLIC source 10)");
                ck(T_OWNER, rd_st[5] === 1'b1, "STATUS.GUARD_FAILED = in FAULT");
                ck(T_SB, rd_sb2[29] === 1'b1, "SCOREBOARD2.fault_any set while a fault is latched");
                if (w9[8]) ck_eq(jt, rd_cur[7:0], w9[7:0], "CUR_NODE = node of the fault (slot = its 3 low bits)");
            end else begin
                ck_eqm(jt, rd_fi, fi_exp, fi_mask, "FAULT_INFO unchanged by an ignored submit");
                ck(jt, rd_ist[1:0] === 2'b00 && rd_ist[6] === 1'b0,
                   "no IRQ_STATUS event from an ignored submit (after W1C)");
            end
            // ----- epoch / owner tag
            if (kind != 2 && !start_rej) begin
                ep0 = rd_os0[15:9]; ep1 = rd_os1[15:9];
                ck(T_OWNER, ((ep1 + 128 - ep0) % 128) == 1, "OWNER_STATUS.epoch increments once per accepted job");
                ck(T_OWNER, rd_os1[23:16] === jid[7:0], "OWNER_STATUS.owner_tag = job code[7:0]");
            end else if (kind == 2) begin
                ck(T_OWNER, rd_os1[15:9] === rd_os0[15:9], "an ignored submit (ENABLE=0, code 0, FAULT latched) does not advance OWNER_STATUS.epoch");
                ck_eq(T_OWNER, rd_os1[23:16], rd_os0[23:16],
                      "an ignored submit does not change OWNER_STATUS.owner_tag (Spec D.3: submit silently dropped / ignored)");
            end
            // ----- job_start pulses
            if (kind == 2) ck(T_PORT, js_cnt == js_before, "no job_start for a submit that is dropped / ignored");
            else if (!start_rej) ck(T_PORT, js_cnt == js_before + 1, "exactly one job_start per accepted submit");
            job_active = 1'b0;
            mon_trace_en = 0;
            model_done = {rd_sb2[19:0], rd_sb1, rd_sb0};
        end
    endtask

    task do_env(input integer base);
        reg [31:0] t;
        begin
            cfg_rdy_mode = scr[base + 1]; cfg_rdy_dly = scr[base + 2]; cfg_nd_dly = scr[base + 3];
            cfg_ret_mode = scr[base + 4]; cfg_ret_dly = scr[base + 5]; cfg_ep_period = scr[base + 6];
            cfg_ep_count = scr[base + 7]; cfg_own_mode = scr[base + 8]; cfg_own_dly = scr[base + 9];
            cfg_q_mode = scr[base + 10]; cfg_q_dly = scr[base + 11]; cfg_wl_dly = scr[base + 12];
            t = scr[base + 13]; cfg_inj_k = (t == 32'hFFFFFFFF) ? -1 : t;
            cfg_inj_dly = scr[base + 14]; cfg_inj_code = scr[base + 15];
            t = scr[base + 16]; cfg_wlerr_k = (t == 32'hFFFFFFFF) ? -1 : t;
            cfg_wlerr_dly = scr[base + 17]; cfg_hang_kind = scr[base + 18];
            t = scr[base + 19]; cfg_hang_k = (t == 32'hFFFFFFFF) ? -1 : t;
        end
    endtask

    task play_suite(input [8*300-1:0] pfx, input integer suite_kind);
        reg [8*320-1:0] path;
        integer sp, base, fin, nrec, tg;
        reg [31:0] op, a, b, m;
        reg [31:0] rd;
        reg [127:0] dd;
        reg [6:0] idx;
        integer sr0;
        begin
            $sformat(path, "%0s.cnt", pfx);
            $readmemh(path, cntw);
            $sformat(path, "%0s.scr", pfx);
            $readmemh(path, scr, 0, cntw[0] - 1);
            $sformat(path, "%0s.trc", pfx);
            $readmemh(path, trc, 0, cntw[1] - 1);
            sp = 0; fin = 0; nrec = 0;
            while (!fin) begin
                base = sp * RECW;
                cur_rec = sp;
                op = scr[base];
                nrec = nrec + 1;
                case (op)
                    OP_END: fin = 1;
                    OP_NOTE: ;
                    OP_WRREG: begin
                        a = scr[base + 1]; b = scr[base + 2];
                        wreg(a[11:0], b);
                    end
                    OP_PATCH: begin
                        m = scr[base + 1];
                        idx = m[6:0];
                        dd = {scr[base + 5], scr[base + 4], scr[base + 3], scr[base + 2]};
                        if (m[16]) hw_put(m[8], idx, dd); else host_put(m[8], idx, dd);
                    end
                    OP_ENV: do_env(base);
                    OP_W1C: begin a = scr[base + 1]; apb_wr(A_IRQ_ST, a); end
                    OP_WAIT: begin a = scr[base + 1]; tick(a); end
                    OP_RDCHK: begin
                        a = scr[base + 1]; b = scr[base + 2]; m = scr[base + 3];
                        apb_rd(a[11:0], rd);
                        tg = (a[11:0] >= A_SB0 && a[11:0] <= A_SB2) ? T_SB : T_REG;
                        if (a[11:0] == A_HOST_STAT) tg = T_HOST;
                        ck_eqm(tg, rd, b, m, "script read-back check (model expectation)");
                    end
                    OP_SRESET: begin
                        sr0 = sr_cnt;
                        soft_reset_seq(14);
                        check_clean(T_SRST);
                        ck(T_PORT, sr_cnt == sr0 + 1, "ctrl_soft_reset pulses exactly once per CTRL.SOFT_RESET");
                        model_done = 84'd0;
                    end
                    OP_ABORT: begin
                        a = scr[base + 1]; b = scr[base + 2]; m = scr[base + 3];
                        do_abort(a, b, m);
                    end
                    OP_SUBMIT: do_submit(base, suite_kind);
                    default: begin
                        ck(T_SCR, 1'b0, "unknown script opcode");
                        fin = 1;
                    end
                endcase
                sp = sp + 1;
            end
            $display("TB_P10_JOB: suite %0s played %0d records", pfx, nrec);
        end
    endtask

    // ------------------------------------------------------------------ job abort by SOFT_RESET (script op and directed)
    task do_abort(input [31:0] jid, input integer dly, input integer gap);
        integer sr0;
        begin
            sr0 = sr_cnt;
            mon_trace_en = 0;
            env_job_begin;
            ctx_jd = sh_jobdesc; ctx_wr = sh_wrow; ctx_wp = sh_wparam; ctx_id = jid;
            ctx_live = 1'b0; ctx_skip = 1'b1; ctx_bad = 1'b0;
            job_active = 1'b1;
            apb_wr(A_SUBMIT, jid);
            tick(dly);
            soft_reset_seq(gap);
            if (gap >= 8) begin
                check_clean(T_SRST);
                ck(T_PORT, sr_cnt == sr0 + 1, "ctrl_soft_reset pulses exactly once per CTRL.SOFT_RESET");
            end
            job_active = 1'b0;
            model_done = 84'd0;
        end
    endtask

    // ------------------------------------------------------------------ directed-test helpers
    localparam integer SCR_BASE_D = SCR_WORDS - 2 * RECW;
    localparam integer TR_BASE_D  = TRC_WORDS - 256;

    function [83:0] bitsr(input integer lo, input integer hi);
        integer i;
        begin
            bitsr = 84'd0;
            for (i = lo; i <= hi; i = i + 1) bitsr[i] = 1'b1;
        end
    endfunction

    task dtr(input integer i, input [7:0] node, input [1:0] rl);
        begin
            trc[TR_BASE_D + i] = {22'd0, rl, node};
        end
    endtask

    // build a SUBMIT record in the scratch area and run it through the same checker as the script suites
    task dj(input [31:0] jid, input integer kind, input [14:0] fi_exp, input [14:0] fi_mask, input integer ntr,
            input [83:0] done_after, input [83:0] done_known, input integer cur_chk, input [7:0] cur_exp,
            input integer flags, input integer tmo);
        integer b;
        reg [7:0] iv, im;
        begin
            apb_wr(A_IRQ_ST, 32'h0000_00FF);
            b = SCR_BASE_D;
            iv = (kind == 0) ? 8'h01 : (kind == 1) ? 8'h02 : 8'h00;
            im = 8'h03;
            scr[b + 0] = OP_SUBMIT; scr[b + 1] = jid; scr[b + 2] = kind; scr[b + 3] = fi_exp;
            scr[b + 4] = fi_mask; scr[b + 5] = 32'd0; scr[b + 6] = 32'd0; scr[b + 7] = TR_BASE_D;
            scr[b + 8] = ntr; scr[b + 9] = cur_chk ? (32'h100 | cur_exp) : 32'd0;
            scr[b + 10] = {16'd0, im, iv}; scr[b + 11] = flags;
            scr[b + 12] = done_after[31:0]; scr[b + 13] = done_after[63:32]; scr[b + 14] = {12'd0, done_after[83:64]};
            scr[b + 15] = done_known[31:0]; scr[b + 16] = done_known[63:32]; scr[b + 17] = {12'd0, done_known[83:64]};
            scr[b + 18] = model_done[31:0]; scr[b + 19] = model_done[63:32]; scr[b + 20] = {12'd0, model_done[83:64]};
            scr[b + 21] = tmo;
            do_submit(b, 0);
        end
    endtask

    localparam [83:0] ALLK = {84{1'b1}};

    // start a job and stop after its first dispatch handshake; the engine never completes the node (cfg_nd_dly = 0)
    task hold_job(input [31:0] jid, input integer tmo);
        integer n;
        begin
            mon_trace_en = 2;
            env_job_begin;
            job_active = 1'b1;
            ctx_jd = sh_jobdesc; ctx_wr = sh_wrow; ctx_wp = sh_wparam; ctx_id = jid;
            ctx_live = 1'b0; ctx_skip = 1'b0; ctx_bad = 1'b0;
            apb_wr(A_SUBMIT, jid);
            n = 0;
            while (hs_idx < 1 && n < tmo) begin tick(1); n = n + 1; end
            ck(T_GEN, n < tmo, "held job reached its first dispatch handshake");
            tick(24);
        end
    endtask

    task end_hold;
        begin
            job_active = 1'b0;
            mon_trace_en = 0;
            soft_reset_seq(14);
            check_clean(T_SRST);
            model_done = 84'd0;
        end
    endtask

    task pulse_node_done;
        begin
            @(negedge clk); node_done = 1'b1;
            @(negedge clk); node_done = 1'b0;
        end
    endtask

    task setup_run;
        begin
            env_defaults;
            wreg(A_CTRL, 32'h0000_0005);
            wreg(A_IRQ_MASK, 32'h0000_00FF);
            wreg(A_PROG_COUNT, 32'd84);
            wreg(A_WDOG, 32'd4096);
            apb_wr(A_IRQ_ST, 32'h0000_00FF);
        end
    endtask

    // ------------------------------------------------------------------ DT1: register fields, read-only registers, unlisted offsets
    task dt_regs;
        reg [31:0] rd, rd2, v, b4, af;
        integer i, k;
        integer offs [0:19];
        integer rwo [0:15];
        begin
            $display("TB_P10_JOB: directed: register fields");
            setup_run;
            apb_rd(A_ID, rd);       ck_eq(T_REG, rd, 32'h4549_5453, "ID reads 0x45495453");
            apb_rd(A_VERSION, rd);  ck_eq(T_REG, rd, 32'h0001_1000, "VERSION reads 0x00011000");
            apb_rd(A_CAPS, rd);     ck_eq(T_REG, rd, 32'h080F_0C06, "CAPS reads 0x080F0C06 (SELFTEST=0)");
            apb_rd(A_CLK_INFO, rd); ck_eq(T_REG, rd[15:0], CLK_MHZ, "CLK_INFO[15:0] = engine clock MHz");
            apb_rd(A_ST_STATUS, rd);ck_eq(T_REG, rd, 32'd0, "ST_STATUS reads 0");
            rwo[0] = A_ID; rwo[1] = A_STATUS; rwo[2] = A_DONE_ID; rwo[3] = A_FAULT; rwo[4] = A_CYCLES;
            rwo[5] = A_VERSION; rwo[6] = A_CAPS; rwo[7] = A_CLK_INFO; rwo[8] = A_ST_STATUS; rwo[9] = A_CUR;
            rwo[10] = A_SB0; rwo[11] = A_SB1; rwo[12] = A_SB2; rwo[13] = A_OWNER; rwo[14] = A_DMA_ST; rwo[15] = A_HOST_STAT;
            for (i = 0; i < 16; i = i + 1) begin
                apb_rd(rwo[i], b4);
                apb_wr(rwo[i], 32'hFFFF_FFFF);
                apb_rd(rwo[i], af);
                ck_eq(T_REG, af, b4, "writes to a read-only register are ignored");
            end
            // free-running counter
            apb_rd(A_CYCLE_CNT, rd); apb_rd(A_CYCLE_CNT, rd2);
            ck(T_CYC, (rd2 - rd) >= 4 && (rd2 - rd) <= 64, "CYCLE_CNT is a free-running counter (two reads a few cycles apart)");
            // JOB_DESC / WROW_BASE / WPARAM_BASE: reset values and field masks
            apb_rd(A_JOB_DESC, rd); ck_eq(T_REG, rd, 32'd0, "JOB_DESC reset value 0 (Spec D.3)");
            v = 32'hFFFF_FFFF; wreg(A_JOB_DESC, v); apb_rd(A_JOB_DESC, rd);
            ck_eq(T_REG, rd, 32'hFFFF_03FF, "JOB_DESC [15:10] are the 6'b0 field of CR-P0-07: read 0");
            wreg(A_JOB_DESC, 32'd0); apb_rd(A_JOB_DESC, rd); ck_eq(T_REG, rd, 32'd0, "JOB_DESC clears");
            v = 32'h1234_5678;
            for (i = 0; i < 24; i = i + 1) begin
                v = v * 32'd1664525 + 32'd1013904223;
                wreg(A_JOB_DESC, v);
                wreg(A_WROW, ~v);
                wreg(A_WPARAM, {v[15:0], v[31:16]});
                apb_rd(A_JOB_DESC, rd);
                ck_eq(T_REG, rd, v & 32'hFFFF_03FF, "JOB_DESC reads back START_NODE/MODEL/FRAME_ID");
                apb_rd(A_WROW, rd);
                ck_eq(T_REG, rd, (~v) & 32'h0000_0FFF, "WROW_BASE reads back [11:0] only (CR-P0-10)");
                apb_rd(A_WPARAM, rd);
                ck_eq(T_REG, rd, {v[15:0], v[31:16]} & 32'h000F_FFFF, "WPARAM_BASE reads back [19:0] only (CR-P0-10)");
            end
            wreg(A_JOB_DESC, 32'd0); wreg(A_WROW, 32'd0); wreg(A_WPARAM, 32'd0);
            apb_rd(A_WROW, rd); ck_eq(T_REG, rd, 32'd0, "WROW_BASE clears");
            // unlisted offsets read 0 and ignore writes (Spec D.3)
            offs[0] = 12'h034; offs[1] = 12'h038; offs[2] = 12'h03C; offs[3] = 12'h048; offs[4] = 12'h04C;
            offs[5] = 12'h098; offs[6] = 12'h09C; offs[7] = 12'h0A0; offs[8] = 12'h0C0; offs[9] = 12'h0FC;
            offs[10] = 12'h100; offs[11] = 12'h104; offs[12] = 12'h140; offs[13] = 12'h14C; offs[14] = 12'h150;
            offs[15] = 12'h200; offs[16] = 12'h7FC; offs[17] = 12'h800; offs[18] = 12'hFFC; offs[19] = 12'h0B0;
            wreg(A_JOB_DESC, 32'h00AA_0147); wreg(A_WROW, 32'h0000_0555); wreg(A_WPARAM, 32'h0005_5555);
            for (i = 0; i < 20; i = i + 1) begin
                apb_wr(offs[i], 32'hFFFF_FFFF);
                apb_rd(offs[i], rd);
                ck_eq(T_APB, rd, 32'd0, "an offset not listed in Spec D.3 reads 0");
            end
            apb_rd(A_JOB_DESC, rd); ck_eq(T_REG, rd, 32'h00AA_0147, "no register aliasing from writes to unlisted offsets (JOB_DESC)");
            apb_rd(A_WROW, rd);     ck_eq(T_REG, rd, 32'h0000_0555, "no register aliasing (WROW_BASE)");
            apb_rd(A_WPARAM, rd);   ck_eq(T_REG, rd, 32'h0005_5555, "no register aliasing (WPARAM_BASE)");
            apb_rd(A_PROG_COUNT, rd); ck_eq(T_REG, rd, 32'd84, "no register aliasing (PROG_COUNT)");
            wreg(A_JOB_DESC, 32'd0); wreg(A_WROW, 32'd0); wreg(A_WPARAM, 32'd0);
            // CTRL: SOFT_RESET self-clears, other bits kept; STATUS.ENABLED follows ENABLE
            wreg(A_CTRL, 32'h0000_0005);
            apb_rd(A_CTRL, rd); ck_eq(T_REG, rd, 32'h0000_0005, "CTRL reads back ENABLE and IRQ_EN");
            apb_rd(A_STATUS, rd); ck(T_OWNER, rd[6] === 1'b1 && rd[0] === 1'b0 && rd[5] === 1'b0 && rd[7] === 1'b0, "STATUS idle: ENABLED=1, BUSY=0, GUARD_FAILED=0, DONE=0");
            ck(T_OWNER, rd[1] === 1'b1 && rd[2] === 1'b0 && rd[4] === 1'b0 && rd[3] === weight_valid,
               "STATUS idle: QUIESCENT=1, PSUM_OWNED=0, TEMPORAL_CLOSED=0, WEIGHT_OWNED = weight_valid");
            wreg(A_CTRL, 32'h0000_0004);
            apb_rd(A_STATUS, rd); ck(T_OWNER, rd[6] === 1'b0, "STATUS.ENABLED = CTRL.ENABLE (0)");
            wreg(A_CTRL, 32'h0000_0005);
            // output_pending / dma_owner / weight_valid reach OWNER_STATUS
            output_pending = 1'b1; dma_owner = 1'b1;
            tick(3);
            apb_rd(A_OWNER, rd);
            ck(T_OWNER, rd[6] === 1'b1 && rd[1] === 1'b1, "OWNER_STATUS.output_pending / dma follow their inputs");
            output_pending = 1'b0; dma_owner = 1'b0;
            tick(3);
            apb_rd(A_OWNER, rd);
            ck(T_OWNER, rd[6] === 1'b0 && rd[1] === 1'b0, "OWNER_STATUS.output_pending / dma clear");
            ck(T_OWNER, rd[5] === weight_valid && rd[4] === param_all_valid, "OWNER_STATUS.weight_valid / PARAM_VALID follow their sources");
            ck(T_OWNER, rd[31:24] === 8'd0, "OWNER_STATUS[31:24] read 0");
        end
    endtask

    // ------------------------------------------------------------------ DT2: HOST_CTRL read-back and read-modify-write
    task dt_hostctrl;
        reg [31:0] rd, rd2;
        reg [127:0] d;
        begin
            $display("TB_P10_JOB: directed: HOST_CTRL");
            setup_run;
            apb_wr(A_HOST_CTRL, 32'd0);
            apb_rd(A_HOST_CTRL, rd);
            ck_eq(T_HOST, rd, 32'd0, "HOST_CTRL reads 0 with irq_en clear");
            apb_wr(A_HOST_CTRL, 32'h0000_0002);
            apb_rd(A_HOST_CTRL, rd);
            ck_eq(T_HOST, rd, 32'h0000_0002, "HOST_CTRL.irq_en written at bit 1 reads back at bit 1 (and not at bit 2 = soft_reset)");
            apb_wr(A_HOST_CTRL, 32'h0000_0000);
            apb_rd(A_HOST_CTRL, rd);
            ck_eq(T_HOST, rd, 32'd0, "HOST_CTRL.irq_en clears");
            // HOST_IDX: [6:0] index, [7] is_param, [8] auto_inc read back; [9] reset_index is an action that clears them
            apb_wr(A_HOST_IDX, 32'h0000_01D3);
            apb_rd(A_HOST_IDX, rd); ck_eq(T_HOST, rd, 32'h0000_01D3, "HOST_IDX reads back index 83, is_param, auto_inc");
            apb_wr(A_HOST_IDX, 32'h0000_0200);
            apb_rd(A_HOST_IDX, rd); ck_eq(T_HOST, rd, 32'h0000_0000, "HOST_IDX.reset_index clears index / is_param / auto_inc and reads 0");
            // firmware style read-modify-write while a 128-bit HOST_DATA word is half assembled
            d = 128'h0123_4567_89AB_CDEF_FEDC_BA98_7654_3210;
            sh_p[47] = d;
            apb_wr(A_HOST_IDX, {23'd0, 1'b0, 1'b1, 7'd47});
            apb_wr(A_HOST_DATA, d[31:0]);
            apb_wr(A_HOST_DATA, d[63:32]);
            apb_rd(A_HOST_CTRL, rd);
            apb_wr(A_HOST_CTRL, rd | 32'h0000_0002);                  // RMW: set irq_en
            apb_rd(A_HOST_CTRL, rd);
            ck_eq(T_HOST, rd, 32'h0000_0002, "after RMW HOST_CTRL reads irq_en = 1 only");
            apb_rd(A_HOST_CTRL, rd2);
            apb_wr(A_HOST_CTRL, rd2 | 32'h0000_0002);                 // a second RMW writes back what it read
            apb_rd(A_HOST_STAT, rd);
            ck(T_HOST, rd[6:0] === 7'd47 && rd[7] === 1'b1 && rd[9] === 1'b0,
               "RMW of HOST_CTRL did not reset the host block index / is_param (no soft_reset kick)");
            apb_wr(A_HOST_DATA, d[95:64]);
            apb_wr(A_HOST_DATA, d[127:96]);
            apb_rd(A_HOST_STAT, rd);
            ck(T_HOST, rd[9] === 1'b0 && rd[8] === 1'b0, "HOST_STAT: no error, not busy after the 128-bit word");
            apb_rd(A_HOST_CTRL, rd);
            ck_eq(T_HOST, rd, 32'h0000_0002, "HOST_CTRL still irq_en = 1");
            // the half-assembled word survived the two RMWs: the dispatch of node 47 carries all four words of the row
            env_defaults; cfg_nd_dly = 0;
            wreg(A_WDOG, 32'd60000);
            wreg(A_JOB_DESC, {16'h0001, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
            hold_job(32'h0000_4701, 600);
            end_hold;
            apb_wr(A_HOST_CTRL, 32'd0);
            host_put(1'b1, 47, dflt_param(47));
        end
    endtask

    // ------------------------------------------------------------------ DT3: context latch at JOB_SUBMIT, absolute weight addressing
    task dt_latch;
        reg [31:0] jd1, jd2, jd3, rd;
        integer js0;
        begin
            $display("TB_P10_JOB: directed: JOB_DESC / WROW_BASE / WPARAM_BASE latch at JOB_SUBMIT");
            setup_run;
            env_defaults; cfg_nd_dly = 0;
            wreg(A_WDOG, 32'd60000);
            host_put(1'b1, 72, {32'hC3C3_0072, 12'hFFF, 10'h3FF, 10'h3FF, 32'h5A5A_0072, 32'hA5A5_0072});
            jd1 = {16'hBEEF, 6'b000000, 2'd3, 8'd72};
            wreg(A_JOB_DESC, jd1); wreg(A_WROW, 32'h0000_0FFF); wreg(A_WPARAM, 32'h000F_FFFF);
            hold_job(32'hA1B2_C3D4, 800);
            ck(T_LATCH, job_start_node === 8'd72 && job_model === 2'd3 && job_frame_id === 16'hBEEF,
               "ports show the latched JOB_DESC (START_NODE 72, MODEL 3, FRAME_ID BEEF)");
            ck(T_LATCH, job_wrow_base === 12'hFFF && job_wparam_base === 20'hFFFFF,
               "ports show the latched WROW_BASE / WPARAM_BASE (all ones)");
            ck_eq(T_LATCH, job_id, 32'hA1B2_C3D4, "job_id port = JOB_SUBMIT code");
            apb_rd(A_CUR, rd); ck_eq(T_LATCH, rd, 32'd72, "CUR_NODE <- START_NODE at submit (CR-P0-07)");
            apb_rd(A_OWNER, rd); ck_eq(T_OWNER, rd[23:16], 8'hD4, "OWNER_STATUS.owner_tag = job code[7:0]");
            // rewrite the registers while the job executes: only the next job may see them
            jd2 = {16'h1234, 6'b111111, 2'd1, 8'd47};
            wreg(A_JOB_DESC, jd2); wreg(A_WROW, 32'hFFFF_F3FA); wreg(A_WPARAM, 32'hFFF0_0123);
            apb_rd(A_JOB_DESC, rd);
            ck_eq(T_REG, rd, {16'h1234, 6'd0, 2'd1, 8'd47}, "JOB_DESC reads the new value while a job runs");
            apb_rd(A_WROW, rd); ck_eq(T_REG, rd, 32'h0000_03FA, "WROW_BASE reads the new value while a job runs");
            apb_rd(A_WPARAM, rd); ck_eq(T_REG, rd, 32'h0000_0123, "WPARAM_BASE reads the new value while a job runs");
            tick(60);
            ck(T_LATCH, job_start_node === 8'd72 && job_model === 2'd3 && job_frame_id === 16'hBEEF &&
                        job_wrow_base === 12'hFFF && job_wparam_base === 20'hFFFFF,
               "register writes while a job runs do not change the running job's context");
            apb_rd(A_CUR, rd); ck_eq(T_LATCH, rd, 32'd72, "CUR_NODE of the running job unchanged by register writes");
            end_hold;
            // next job picks up the new values
            hold_job(32'h0000_0102, 800);
            ck(T_LATCH, job_start_node === 8'd47 && job_model === 2'd1 && job_frame_id === 16'h1234 &&
                        job_wrow_base === 12'h3FA && job_wparam_base === 20'h00123,
               "the next accepted submit latches the values written meanwhile");
            apb_rd(A_CUR, rd); ck_eq(T_LATCH, rd, 32'd47, "CUR_NODE <- the new START_NODE");
            end_hold;
            // a dropped submit (ENABLE = 0) must not latch anything: finish a one-node job, then submit with ENABLE = 0
            host_put(1'b0, 47, set_next(dflt_desc(47), 8'hFF));
            env_defaults; cfg_nd_dly = 4;
            wreg(A_JOB_DESC, {16'h1234, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'h0000_03FA); wreg(A_WPARAM, 32'h0000_0123);
            dtr(0, 8'd47, 2'd1);
            dj(32'h0000_0104, 0, 15'd0, 15'h7FFF, 1, bitsr(47, 47), ALLK, 0, 8'd0, 2, 3000);
            wreg(A_CTRL, 32'h0000_0004);
            jd3 = {16'hAAAA, 6'd0, 2'd2, 8'd60};
            wreg(A_JOB_DESC, jd3); wreg(A_WROW, 32'h0000_0077); wreg(A_WPARAM, 32'h0000_0888);
            js0 = js_cnt;
            apb_wr(A_SUBMIT, 32'h0000_0077);
            tick(300);
            ck(T_LATCH, job_start_node === 8'd47 && job_model === 2'd1 && job_frame_id === 16'h1234 &&
                        job_wrow_base === 12'h3FA && job_wparam_base === 20'h00123,
               "a submit dropped because ENABLE = 0 latches nothing (Spec D.3: silently dropped)");
            ck(T_PORT, js_cnt == js0, "no job_start for a submit dropped because ENABLE = 0");
            ck(T_DONE, busy === 1'b0 && disp_valid === 1'b0 && fault_info === 15'd0, "a dropped submit starts nothing and raises nothing");
            wreg(A_CTRL, 32'h0000_0005);
            soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
            wreg(A_JOB_DESC, 32'd0); wreg(A_WROW, 32'd0); wreg(A_WPARAM, 32'd0);
            host_put(1'b0, 47, dflt_desc(47));
            host_put(1'b1, 72, dflt_param(72));
        end
    endtask

    // ------------------------------------------------------------------ DT4: JOB_SUBMIT rules (busy -> 0x06, ignored while FAULT, back to back)
    task dt_submit_rules;
        integer i, js0, n;
        reg [31:0] rd, did0, fi0;
        integer offs [0:4];
        reg saw_busy;
        begin
            $display("TB_P10_JOB: directed: JOB_SUBMIT rules");
            setup_run;
            env_defaults; cfg_nd_dly = 0;
            wreg(A_WDOG, 32'd60000);
            offs[0] = 3; offs[1] = 40; offs[2] = 125; offs[3] = 135; offs[4] = 200;
            for (i = 0; i < 5; i = i + 1) begin
                wreg(A_JOB_DESC, {16'h0001, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
                apb_wr(A_IRQ_ST, 32'hFF);
                apb_rd(A_DONE_ID, did0);
                mon_trace_en = 0; env_job_begin; job_active = 1'b1; ctx_skip = 1'b1; ctx_live = 1'b0;
                apb_wr(A_SUBMIT, 32'h0000_0A00 + i);
                tick(offs[i]);
                js0 = js_cnt;
                apb_wr(A_SUBMIT, 32'h0000_0B00 + i);                  // a second submit while the first job is busy
                tick(30);
                apb_rd(A_FAULT, rd);
                ck_eq(T_BUSY, rd[7:0], 32'h06, "JOB_SUBMIT while busy raises FAULT 0x06 (Spec D.3 / D.5)");
                ck_eq(T_BUSY, rd[12:10], 32'd7, "FAULT slot = 3 low bits of the running node (47)");
                warn_soft(rd, 32'h0000_2200, 32'h0000_6300, "0x06 source CSR / type protocol");
                apb_rd(A_IRQ_ST, rd);
                ck(T_BUSY, rd[1] === 1'b1 && rd[0] === 1'b0, "FAULT interrupt flag set by a busy submit");
                ck(T_BUSY, plic_irq[1] === 1'b1 && irq === 1'b1, "FAULT interrupt asserted (PLIC source 5)");
                apb_rd(A_STATUS, rd);
                ck(T_BUSY, rd[5] === 1'b1, "STATUS.GUARD_FAILED after FAULT 0x06");
                ck(T_PORT, js_cnt == js0, "no job_start for a submit refused as busy");
                apb_rd(A_DONE_ID, rd); ck_eq(T_BUSY, rd, did0, "JOB_DONE_ID untouched by a refused submit");
                // the engine now finishes the node late: a faulted job must not complete
                pulse_node_done;
                tick(60);
                apb_rd(A_DONE_ID, rd); ck_eq(T_BUSY, rd, did0, "a faulted job does not complete when node_done arrives late");
                apb_rd(A_FAULT, rd); ck_eq(T_BUSY, rd[7:0], 32'h06, "FAULT_INFO latched until SOFT_RESET (cause stays 0x06)");
                ck(T_DONE, score_done[47] === 1'b0, "done bit of the interrupted node stays 0");
                // submit while FAULT is latched: ignored, no new event
                apb_wr(A_IRQ_ST, 32'hFF);
                tick(5);
                js0 = js_cnt;
                apb_wr(A_SUBMIT, 32'h0000_0C00 + i);
                tick(300);
                apb_rd(A_FAULT, fi0); ck_eq(T_BUSY, fi0[7:0], 32'h06, "a submit while FAULT is latched is ignored (cause unchanged)");
                apb_rd(A_IRQ_ST, rd);
                ck(T_IRQ, rd[1:0] === 2'b00, "W1C of the FAULT flag holds: no re-assert from the latched fault or an ignored submit");
                ck(T_IRQ, plic_irq[1] === 1'b0, "fault interrupt low after W1C");
                ck(T_PORT, js_cnt == js0, "no job_start for a submit ignored while FAULT");
                job_active = 1'b0;
                soft_reset_seq(14);
                check_clean(T_SRST);
                model_done = 84'd0;
            end
            // back-to-back: the next submit right after DONE is accepted
            env_defaults; cfg_nd_dly = 4;
            host_put(1'b0, 48, set_next(dflt_desc(48), 8'hFF));
            wreg(A_JOB_DESC, {16'h0007, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
            apb_wr(A_IRQ_ST, 32'hFF);
            mon_trace_en = 2; env_job_begin; job_active = 1'b1; ctx_jd = sh_jobdesc; ctx_wr = sh_wrow; ctx_wp = sh_wparam;
            ctx_id = 32'h0000_0D01; ctx_live = 1'b0; ctx_skip = 1'b0; ctx_bad = 1'b0;
            apb_wr(A_SUBMIT, 32'h0000_0D01);
            saw_busy = 1'b0; n = 0;
            while (!(saw_busy && busy === 1'b0) && n < 4000) begin tick(1); n = n + 1; if (busy === 1'b1) saw_busy = 1'b1; end
            ck(T_BUSY, n < 4000, "first job of the back-to-back pair finished");
            ctx_id = 32'h0000_0D02; ctx_live = 1'b0;
            apb_wr(A_SUBMIT, 32'h0000_0D02);                       // submit as soon as busy fell
            saw_busy = 1'b0; n = 0;
            while (!(saw_busy && busy === 1'b0) && n < 4000) begin tick(1); n = n + 1; if (busy === 1'b1) saw_busy = 1'b1; end
            ck(T_BUSY, n < 4000, "second job of the back-to-back pair finished");
            tick(20);
            apb_rd(A_DONE_ID, rd); ck_eq(T_BUSY, rd, 32'h0000_0D02, "back-to-back submit right after DONE is accepted and completes");
            apb_rd(A_FAULT, rd); ck_eq(T_BUSY, rd, 32'd0, "no fault after a back-to-back submit");
            job_active = 1'b0; mon_trace_en = 0;
            soft_reset_seq(14);
            check_clean(T_SRST);
            model_done = 84'd0;
            host_put(1'b0, 48, dflt_desc(48));
        end
    endtask

    // ------------------------------------------------------------------ DT5: watchdog (threshold, engine_progress, latch)
    task dt_watchdog;
        integer T, i, d, n, tv0, tv1, tv2, tcur;
        reg [31:0] rd, fi1;
        integer ept;
        begin
            $display("TB_P10_JOB: directed: watchdog");
            setup_run;
            // register
            apb_wr(A_WDOG, 32'd0);        apb_rd(A_WDOG, rd); ck_eq(T_WDOG, rd, 32'd1, "WATCHDOG: write 0 reads 1 (Spec D.3)");
            apb_wr(A_WDOG, 32'h0000_1234);apb_rd(A_WDOG, rd); ck_eq(T_WDOG, rd, 32'h0000_1234, "WATCHDOG reads back");
            apb_wr(A_WDOG, 32'h0000_FFFF);apb_rd(A_WDOG, rd); ck_eq(T_WDOG, rd, 32'h0000_FFFF, "WATCHDOG reads back 16 bits");
            apb_wr(A_WDOG, 32'hFFFF_FFFF);apb_rd(A_WDOG, rd);
            $display("TB_P10_JOB: OBSERVE WATCHDOG written 0xFFFFFFFF reads 0x%08h (Spec D.3 gives no width for the threshold)", rd);
            observes = observes + 1;
            // no spurious expiry while idle, and with a threshold just above the 120-cycle serial CRC
            apb_wr(A_WDOG, 32'd256);
            tick(1500);
            apb_rd(A_FAULT, rd); ck_eq(T_WDOG, rd, 32'd0, "no watchdog expiry while idle (threshold 256, 1500 cycles)");
            apb_rd(A_IRQ_ST, rd); ck(T_WDOG, rd[6] === 1'b0 && rd[1] === 1'b0, "no IRQ_STATUS event while idle");
            env_defaults; cfg_nd_dly = 4;
            host_put(1'b0, 49, set_next(dflt_desc(49), 8'hFF));
            wreg(A_JOB_DESC, {16'h0003, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
            dtr(0, 8'd47, 2'd2); dtr(1, 8'd48, 2'd2); dtr(2, 8'd49, 2'd2);
            dj(32'h0000_0E01, 0, 15'd0, 15'h7FFF, 3, model_done | bitsr(47, 49), ALLK, 0, 8'd0, 2, 3000);
            apb_rd(A_FAULT, rd); ck_eq(T_WDOG, rd, 32'd0, "a normal job completes with WATCHDOG = 256 (progress = state changes, CRC end, handshakes)");
            soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
            host_put(1'b0, 49, dflt_desc(49));
            // expiry time for several thresholds: the node is dispatched and the engine never answers
            for (i = 0; i < 3; i = i + 1) begin
                T = (i == 0) ? 256 : (i == 1) ? 777 : 1500;
                env_defaults; cfg_nd_dly = 0;
                wreg(A_WDOG, T);
                apb_wr(A_IRQ_ST, 32'hFF);
                wreg(A_JOB_DESC, {16'h0004, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
                mon_trace_en = 2; env_job_begin; job_active = 1'b1;
                ctx_jd = sh_jobdesc; ctx_wr = sh_wrow; ctx_wp = sh_wparam; ctx_id = 32'h0000_0F00 + i;
                ctx_live = 1'b0; ctx_skip = 1'b0; ctx_bad = 1'b0;
                apb_wr(A_SUBMIT, 32'h0000_0F00 + i);
                n = 0;
                while (first_fault_cyc < 0 && n < T + 1200) begin tick(1); n = n + 1; end
                ck(T_WDOG, first_fault_cyc >= 0, "watchdog expired for a node the engine never completes");
                d = first_fault_cyc - hs_cyc;
                ck(T_WDOG, d >= T - 3 && d <= T + 12, "FAULT 0x04 appears WATCHDOG cycles after the last progress (the dispatch handshake)");
                if (d < T - 3 || d > T + 12) $display("TB_P10_JOB:    threshold=%0d measured=%0d", T, d);
                tick(40);
                apb_rd(A_FAULT, rd);
                ck_eq(T_WDOG, rd[7:0], 32'h04, "watchdog expiry latches FAULT_INFO cause 0x04");
                ck_eq(T_WDOG, rd[12:10], 32'd7, "watchdog slot = 3 low bits of the executing node");
                warn_soft(rd, 32'h0000_4200, 32'h0000_6300, "0x04 source CSR / type timeout");
                apb_rd(A_IRQ_ST, rd);
                ck(T_WDOG, rd[6] === 1'b1, "IRQ_STATUS[6] WATCHDOG set");
                ck(T_WDOG, plic_irq[6] === 1'b1 && irq_watchdog === 1'b1 && irq === 1'b1, "watchdog interrupt asserted (PLIC source 10)");
                // the latched fault stays until SOFT_RESET: no second expiry, W1C holds
                apb_wr(A_IRQ_ST, 32'hFF);
                tick(T + 100);
                apb_rd(A_FAULT, fi1);
                ck_eq(T_WDOG, fi1[7:0], 32'h04, "FAULT_INFO unchanged long after the expiry (latched until SOFT_RESET)");
                apb_rd(A_IRQ_ST, rd);
                ck(T_IRQ, rd[6:0] === 7'd0, "after W1C no new IRQ_STATUS event while the fault stays latched (edge-set flags)");
                job_active = 1'b0; mon_trace_en = 0;
                soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
            end
            // engine_progress holds the watchdog off, and the expiry is counted from the last pulse
            env_defaults; cfg_nd_dly = 0; cfg_ep_period = 100; cfg_ep_count = 10;
            T = 300;
            wreg(A_WDOG, T);
            apb_wr(A_IRQ_ST, 32'hFF);
            wreg(A_JOB_DESC, {16'h0005, 6'd0, 2'd1, 8'd47});
            mon_trace_en = 2; env_job_begin; job_active = 1'b1;
            ctx_jd = sh_jobdesc; ctx_wr = sh_wrow; ctx_wp = sh_wparam; ctx_id = 32'h0000_0F10;
            ctx_live = 1'b0; ctx_skip = 1'b0; ctx_bad = 1'b0;
            apb_wr(A_SUBMIT, 32'h0000_0F10);
            n = 0;
            while (first_fault_cyc < 0 && n < 4000) begin tick(1); n = n + 1; end
            ck(T_WDOG, first_fault_cyc >= 0, "watchdog expired after the last engine_progress pulse");
            d = first_fault_cyc - ep_last_cyc;
            ck(T_WDOG, d >= T - 3 && d <= T + 12, "expiry is WATCHDOG cycles after the last engine_progress pulse");
            if (d < T - 3 || d > T + 12) $display("TB_P10_JOB:    threshold=%0d measured_from_last_ep=%0d", T, d);
            ck(T_WDOG, ep_last_cyc - hs_cyc >= 9 * 100, "engine_progress pulses kept the watchdog from expiring for >= 900 cycles (3 thresholds)");
            job_active = 1'b0; mon_trace_en = 0;
            soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
            // a long node with continuous progress completes although it runs far longer than the threshold
            env_defaults; cfg_nd_dly = 2500; cfg_ep_period = 100; cfg_ep_count = 0;
            host_put(1'b0, 48, set_next(dflt_desc(48), 8'hFF));
            wreg(A_WDOG, 32'd300);
            wreg(A_JOB_DESC, {16'h0006, 6'd0, 2'd1, 8'd47});
            dtr(0, 8'd47, 2'd2); dtr(1, 8'd48, 2'd2);
            dj(32'h0000_0E02, 0, 15'd0, 15'h7FFF, 2, model_done | bitsr(47, 48), ALLK, 0, 8'd0, 2, 12000);
            apb_rd(A_FAULT, rd); ck_eq(T_WDOG, rd, 32'd0, "a node running 8x longer than WATCHDOG completes while it reports progress");
            soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
            host_put(1'b0, 48, dflt_desc(48));
            wreg(A_WDOG, 32'd4096);
        end
    endtask

    // ------------------------------------------------------------------ DT6: SCOREBOARD0..2 layout and hold
    task dt_sb2;
        reg [31:0] rd, s0, s1, s2, os, st;
        integer i;
        begin
            $display("TB_P10_JOB: directed: SCOREBOARD layout");
            setup_run;
            check_clean(T_SB);
            // while node 72 executes: busy_count = 1, busy_any = 1, fault_any = 0, no done bit yet
            env_defaults; cfg_nd_dly = 0;
            wreg(A_WDOG, 32'd60000);
            wreg(A_JOB_DESC, {16'h0008, 6'd0, 2'd3, 8'd72}); wreg(A_WROW, 32'd1347); wreg(A_WPARAM, 32'h0006_B3A0);
            hold_job(32'h0000_0801, 800);
            apb_rd(A_SB0, s0); apb_rd(A_SB1, s1); apb_rd(A_SB2, s2); apb_rd(A_OWNER, os); apb_rd(A_STATUS, st);
            ck_eq(T_SB, s0, 32'd0, "SCOREBOARD0 empty while the first node of a fresh job executes");
            ck_eq(T_SB, s1, 32'd0, "SCOREBOARD1 empty while the first node of a fresh job executes");
            ck_eq(T_SB, s2, 32'h1010_0000, "SCOREBOARD2 while a node executes: busy_count=1 [27:20], busy_any=1 [28], fault_any=0 [29] (Spec D.3)");
            ck(T_OWNER, os[7] === 1'b1 && os[8] === 1'b0, "OWNER_STATUS busy_any=1 fault_any=0 while a node executes");
            ck(T_OWNER, st[0] === 1'b1, "STATUS.BUSY while a job runs");
            end_hold;
            // full chain of model 3 -> done[83:72] lands in SCOREBOARD2[19:8]
            env_defaults; cfg_nd_dly = 6;
            wreg(A_JOB_DESC, {16'h0009, 6'd0, 2'd3, 8'd72}); wreg(A_WROW, 32'd1347); wreg(A_WPARAM, 32'h0006_B3A0);
            for (i = 0; i < 12; i = i + 1) dtr(i, 72 + i, 2'd2);
            dj(32'h0000_0802, 0, 15'd0, 15'h7FFF, 12, bitsr(72, 83), ALLK, 0, 8'd0, 2, 9000);
            apb_rd(A_SB0, s0); apb_rd(A_SB1, s1); apb_rd(A_SB2, s2);
            ck_eq(T_SB, s2, 32'h000F_FF00, "SCOREBOARD2 after model 3: done[83:72] in [19:8], busy_count/busy_any/fault_any 0");
            ck(T_SB, s0 === 32'd0 && s1 === 32'd0, "SCOREBOARD0/1 untouched by a model-3 job");
            // hold: a model-1 job leaves SCOREBOARD2 alone and fills done[59:47]
            env_defaults; cfg_nd_dly = 6;
            wreg(A_JOB_DESC, {16'h000A, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
            for (i = 0; i < 13; i = i + 1) dtr(i, 47 + i, 2'd2);
            dj(32'h0000_0803, 0, 15'd0, 15'h7FFF, 13, model_done | bitsr(47, 59), ALLK, 0, 8'd0, 2, 9000);
            apb_rd(A_SB0, s0); apb_rd(A_SB1, s1); apb_rd(A_SB2, s2);
            ck_eq(T_SB, s1, 32'h0FFF_8000, "SCOREBOARD1 after model 1: done[59:47] = [27:15]");
            ck_eq(T_SB, s2, 32'h000F_FF00, "SCOREBOARD2 holds its done bits across a later job (D.11)");
            ck_eq(T_SB, s0, 32'd0, "SCOREBOARD0 still empty");
            // fault_any: a node_fault of the plate job (dispatch 2 reports code 0x09)
            env_defaults; cfg_nd_dly = 6; cfg_inj_k = 2; cfg_inj_dly = 5; cfg_inj_code = 9;
            wreg(A_JOB_DESC, {16'h000B, 6'd0, 2'd2, 8'd60}); wreg(A_WROW, 32'd1198); wreg(A_WPARAM, 32'h0006_94B0);
            dtr(0, 8'd60, 2'd2); dtr(1, 8'd61, 2'd2); dtr(2, 8'd62, 2'd2);
            dj(32'h0000_0804, 1, 15'h1809, 15'h1CFF, 3, model_done | bitsr(60, 61), ALLK, 1, 8'd62, 0, 4000);
            apb_rd(A_SB0, s0); apb_rd(A_SB1, s1); apb_rd(A_SB2, s2); apb_rd(A_OWNER, os);
            ck_eq(T_SB, s2 & 32'hE00F_FFFF, 32'h200F_FF00, "SCOREBOARD2 after a fault: fault_any [29]=1, done bits held, reserved [31:30]=0");
            ck_eq(T_SB, s1, 32'h3FFF_8000, "SCOREBOARD1: nodes 60,61 done, node 62 (faulted) clear, model-1 bits held");
            ck(T_OWNER, os[8] === 1'b1, "OWNER_STATUS.fault_any set");
            soft_reset_seq(14);
            check_clean(T_SRST);
            model_done = 84'd0;
            env_defaults;
        end
    endtask

    // ------------------------------------------------------------------ DT7: interrupt gating (IRQ_STATUS / IRQ_MASK / CTRL.IRQ_EN) for job events
    task dt_irq;
        reg [31:0] rd;
        integer i;
        begin
            $display("TB_P10_JOB: directed: job interrupts");
            setup_run;
            env_defaults; cfg_nd_dly = 4;
            host_put(1'b0, 48, set_next(dflt_desc(48), 8'hFF));
            wreg(A_JOB_DESC, {16'h000C, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
            dtr(0, 8'd47, 2'd2); dtr(1, 8'd48, 2'd2);
            wreg(A_CTRL, 32'h0000_0001);                                  // ENABLE, IRQ_EN = 0
            dj(32'h0000_0C01, 0, 15'd0, 15'h7FFF, 2, model_done | bitsr(47, 48), ALLK, 0, 8'd0, 2, 3000);
            // dj checked irq === 1 assuming IRQ_EN = 1; here IRQ_EN was 0, so that check is expected to be the only difference
            // (counted as a mismatch in T_IRQ by design if irq were still asserted)
            apb_rd(A_IRQ_ST, rd);
            ck(T_IRQ, rd[0] === 1'b1, "JOB_DONE flag set");
            ck(T_IRQ, plic_irq[0] === 1'b1 && irq_done === 1'b1, "plic_irq[0] follows IRQ_STATUS & IRQ_MASK independent of CTRL.IRQ_EN");
            ck(T_IRQ, irq === 1'b0, "irq (merged) is gated by CTRL.IRQ_EN = 0");
            wreg(A_CTRL, 32'h0000_0005);
            tick(3);
            ck(T_IRQ, irq === 1'b1, "irq asserts when CTRL.IRQ_EN is set and a masked-in source is pending");
            wreg(A_IRQ_MASK, 32'h0000_00FE);
            tick(3);
            ck(T_IRQ, plic_irq[0] === 1'b0 && irq === 1'b0, "IRQ_MASK bit 0 = 0 blocks JOB_DONE (plic_irq and irq)");
            apb_rd(A_IRQ_ST, rd); ck(T_IRQ, rd[0] === 1'b1, "IRQ_STATUS keeps the flag while masked");
            wreg(A_IRQ_MASK, 32'h0000_00FF);
            tick(3);
            ck(T_IRQ, plic_irq[0] === 1'b1 && irq === 1'b1, "unmasking exposes the pending flag again");
            // W1C only clears the written bits; writing 0 changes nothing
            dma_done = 1'b1; tick(1); dma_done = 1'b0; tick(2);
            apb_rd(A_IRQ_ST, rd); ck(T_IRQ, rd[2:0] === 3'b101, "IRQ_STATUS holds JOB_DONE and DMA_DONE");
            apb_wr(A_IRQ_ST, 32'h0);
            apb_rd(A_IRQ_ST, rd); ck(T_IRQ, rd[2:0] === 3'b101, "writing 0 to IRQ_STATUS clears nothing (W1C)");
            apb_wr(A_IRQ_ST, 32'h1);
            apb_rd(A_IRQ_ST, rd); ck(T_IRQ, rd[2:0] === 3'b100, "W1C bit 0 clears JOB_DONE only");
            apb_wr(A_IRQ_ST, 32'h4);
            apb_rd(A_IRQ_ST, rd); ck(T_IRQ, rd[2:0] === 3'b000 && irq === 1'b0, "W1C bit 2 clears DMA_DONE; irq drops");
            tick(40);
            apb_rd(A_IRQ_ST, rd); ck(T_IRQ, rd[2:0] === 3'b000, "a cleared JOB_DONE does not come back by itself");
            soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
            host_put(1'b0, 48, dflt_desc(48));
        end
    endtask

    // ------------------------------------------------------------------ DT8: SOFT_RESET at every phase of a job, then a new job right away
    task dt_srst;
        integer i, kk, gap, variant, jb;
        integer koffs [0:24];
        reg [31:0] rd;
        reg [127:0] d60, d61;
        begin
            $display("TB_P10_JOB: directed: SOFT_RESET sweep");
            setup_run;
            koffs[0] = 1;   koffs[1] = 2;   koffs[2] = 3;   koffs[3] = 4;   koffs[4] = 6;
            koffs[5] = 9;   koffs[6] = 14;  koffs[7] = 30;  koffs[8] = 70;  koffs[9] = 100;
            koffs[10] = 118; koffs[11] = 121; koffs[12] = 124; koffs[13] = 126; koffs[14] = 128;
            koffs[15] = 130; koffs[16] = 131; koffs[17] = 132; koffs[18] = 134; koffs[19] = 136;
            koffs[20] = 140; koffs[21] = 145; koffs[22] = 160; koffs[23] = 200; koffs[24] = 260;
            d60 = dflt_desc(60);
            d61 = dflt_desc(61);
            for (i = 0; i < 25; i = i + 1) begin
                gap = (i % 6 == 0) ? 2 : (i % 6 == 1) ? 3 : (i % 6 == 2) ? 5 : (i % 6 == 3) ? 8 : (i % 6 == 4) ? 12 : 20;
                variant = i % 2;
                env_defaults; cfg_nd_dly = 30;
                wreg(A_JOB_DESC, {16'h0100 + i[15:0], 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
                apb_wr(A_IRQ_ST, 32'hFF);
                do_abort(32'h0000_5000 + i, koffs[i], gap);
                // job B right after the reset
                env_defaults; cfg_nd_dly = 4;
                if (variant == 0) begin
                    host_put(1'b0, 61, set_next(d61, 8'hFF));
                    wreg(A_JOB_DESC, {16'h0200 + i[15:0], 6'd0, 2'd2, 8'd60}); wreg(A_WROW, 32'd1198); wreg(A_WPARAM, 32'h0006_94B0);
                    apb_wr(A_IRQ_ST, 32'hFF);
                    dtr(0, 8'd60, 2'd1); dtr(1, 8'd61, 2'd1);
                    dj(32'h0000_5100 + i, 0, 15'd0, 15'h7FFF, 2, bitsr(60, 61), ALLK, 0, 8'd0, 2, 3000);
                    soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
                    host_put(1'b0, 61, d61);
                end else begin
                    host_put(1'b0, 60, d60 ^ (128'd1 << 100));                 // CRC of node 60 now wrong
                    wreg(A_JOB_DESC, {16'h0300 + i[15:0], 6'd0, 2'd2, 8'd60}); wreg(A_WROW, 32'd1198); wreg(A_WPARAM, 32'h0006_94B0);
                    apb_wr(A_IRQ_ST, 32'hFF);
                    dj(32'h0000_5200 + i, 1, 15'h1203, 15'h7FFF, 0, 84'd0, ~(84'd1 << 60), 1, 8'd60, 0, 3000);
                    soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
                    host_put(1'b0, 60, d60);
                end
            end
            env_defaults;
        end
    endtask

    // ------------------------------------------------------------------ DT9: SUBMIT / SOFT_RESET in consecutive APB transfers
    task dt_srst_tight;
        integer i, gap, sr0;
        reg [127:0] d61;
        reg [31:0] rd;
        begin
            $display("TB_P10_JOB: directed: SUBMIT / SOFT_RESET back to back");
            setup_run;
            d61 = dflt_desc(61);
            host_put(1'b0, 61, set_next(d61, 8'hFF));
            for (i = 0; i < 10; i = i + 1) begin
                gap = (i < 5) ? i : (i - 5);
                env_defaults; cfg_nd_dly = 6;
                wreg(A_JOB_DESC, {16'h0400 + i[15:0], 6'd0, 2'd2, 8'd60}); wreg(A_WROW, 32'd1198); wreg(A_WPARAM, 32'h0006_94B0);
                apb_wr(A_IRQ_ST, 32'hFF);
                if (i < 5) begin
                    // JOB_SUBMIT then SOFT_RESET `gap` cycles later: everything is back to idle, no stale job
                    sr0 = sr_cnt;
                    mon_trace_en = 0; env_job_begin; job_active = 1'b1; ctx_skip = 1'b1; ctx_live = 1'b0;
                    env_kill = 1'b1; env_kill_until = cyc + 40; soft_until = cyc + 80; sr_exp = sr_exp + 1;
                    apb_wr2(A_SUBMIT, 32'h0000_6000 + i, gap, A_CTRL, 32'h0000_0007);
                    sh_ctrl = 32'h0000_0005;
                    tick(30);
                    job_active = 1'b0;
                    check_clean(T_SRST);
                    ck(T_PORT, sr_cnt == sr0 + 1, "ctrl_soft_reset pulses once for the SOFT_RESET that follows a submit");
                    tick(200);
                    ck(T_SRST, busy === 1'b0 && disp_valid === 1'b0 && fault_info === 15'd0,
                       "no job survives a SOFT_RESET issued right behind JOB_SUBMIT");
                    model_done = 84'd0;
                end else begin
                    // SOFT_RESET then JOB_SUBMIT `gap` cycles later: the submit right behind the reset is accepted and runs
                    env_kill = 1'b1; env_kill_until = cyc + 20; soft_until = cyc + 60; sr_exp = sr_exp + 1;
                    mon_trace_en = 1; env_job_begin; job_active = 1'b1;
                    ctx_jd = sh_jobdesc; ctx_wr = sh_wrow; ctx_wp = sh_wparam; ctx_id = 32'h0000_6100 + i;
                    ctx_live = 1'b0; ctx_skip = 1'b0; ctx_bad = 1'b0;
                    dtr(0, 8'd60, 2'd1); dtr(1, 8'd61, 2'd1);
                    tr_off = TR_BASE_D; tr_len = 2;
                    model_done = 84'd0; cum_done = 84'd0;
                    apb_wr2(A_CTRL, 32'h0000_0007, gap, A_SUBMIT, 32'h0000_6100 + i);
                    sh_ctrl = 32'h0000_0005;
                    n_wait_job(3000);
                    tick(24);
                    apb_rd(A_DONE_ID, rd);
                    ck_eq(T_SRST, rd, 32'h0000_6100 + i, "a JOB_SUBMIT right behind SOFT_RESET is accepted and the job completes");
                    apb_rd(A_FAULT, rd); ck_eq(T_SRST, rd, 32'd0, "no fault for a submit right behind SOFT_RESET");
                    ck_eq(T_SRST, hs_idx, 2, "the job after SOFT_RESET dispatched its two nodes");
                    apb_rd(A_SB0, rd);
                    job_active = 1'b0; mon_trace_en = 0;
                end
                soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
            end
            host_put(1'b0, 61, d61);
        end
    endtask

    // wait until a started job has finished (busy fell after having been high) or the timeout expires
    task n_wait_job(input integer tmo);
        integer n;
        reg saw;
        begin
            saw = 1'b0; n = 0;
            while (!(saw && busy === 1'b0) && n < tmo) begin
                tick(1); n = n + 1;
                if (busy === 1'b1) saw = 1'b1;
            end
            ck(T_SRST, n < tmo, "job finished within the timeout");
        end
    endtask

    // ------------------------------------------------------------------ DT10: observations of behaviour the Spec does not define (logged, never counted)
    task run_free(input [31:0] jid, input integer tmo);
        integer n;
        reg saw;
        begin
            mon_trace_en = 2; env_job_begin; job_active = 1'b1;
            ctx_jd = sh_jobdesc; ctx_wr = sh_wrow; ctx_wp = sh_wparam; ctx_id = jid;
            ctx_live = 1'b0; ctx_skip = 1'b1; ctx_bad = 1'b0;
            apb_wr(A_SUBMIT, jid);
            saw = 1'b0; n = 0;
            while (n < tmo && !(saw && busy === 1'b0) && fault_info[7:0] === 8'h00) begin
                tick(1); n = n + 1;
                if (busy === 1'b1) saw = 1'b1;
            end
            tick(20);
            job_active = 1'b0; mon_trace_en = 0;
        end
    endtask

    task obs_line(input [1023:0] what, input [31:0] v1, input [31:0] v2);
        begin
            observes = observes + 1;
            $display("TB_P10_JOB: OBSERVE %0s: %0d / 0x%0h", what, v1, v2);
        end
    endtask

    task dt_probe;
        reg [127:0] d, dsave;
        reg [31:0] rd;
        integer js0;
        begin
            $display("TB_P10_JOB: directed: observations of Spec-silent behaviour");
            setup_run;
            env_defaults; cfg_nd_dly = 3;
            wreg(A_JOB_DESC, {16'h0900, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
            // (1) G = 0
            dsave = dflt_desc(47);
            d = dsave; d[29:26] = 4'd0; d = with_crc(d);
            host_put(1'b0, 47, d);
            run_free(32'h0000_9001, 800);
            apb_rd(A_FAULT, rd);
            obs_line("descriptor with G = 0 -> FAULT_INFO cause (0 = accepted) / handshakes", rd[7:0], hs_idx);
            soft_reset_seq(14); host_put(1'b0, 47, dsave);
            // (2) param_idx >= 84
            d = dsave; d[76:69] = 8'd200; d = with_crc(d);
            host_put(1'b0, 47, d);
            run_free(32'h0000_9002, 800);
            apb_rd(A_FAULT, rd);
            obs_line("descriptor with param_idx = 200 -> FAULT_INFO cause / handshakes", rd[7:0], hs_idx);
            soft_reset_seq(14); host_put(1'b0, 47, dsave);
            // (3) dependency index in [PROG_COUNT, 84) with a stale done bit
            soft_reset_seq(14);
            env_defaults; cfg_nd_dly = 3;
            wreg(A_JOB_DESC, {16'h0901, 6'd0, 2'd2, 8'd60}); wreg(A_WROW, 32'd1198); wreg(A_WPARAM, 32'h0006_94B0);
            run_free(32'h0000_9003, 6000);                              // chain 60..71 -> done[71:60] = 1
            apb_rd(A_FAULT, rd);
            wreg(A_PROG_COUNT, 32'd60);
            d = dflt_desc(48); d[85:78] = 8'd70; d = with_crc(d);
            host_put(1'b0, 48, d);
            wreg(A_JOB_DESC, {16'h0902, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
            run_free(32'h0000_9004, 3000);
            apb_rd(A_FAULT, rd);
            obs_line("dep_b = 70 >= PROG_COUNT = 60 with done[70] = 1 -> FAULT_INFO cause (0 = accepted) / handshakes", rd[7:0], hs_idx);
            wreg(A_PROG_COUNT, 32'd84);
            soft_reset_seq(14); host_put(1'b0, 48, dflt_desc(48));
            // (4) a chain that loops (60 -> 61 -> 60)
            d = dflt_desc(61); d[15:8] = 8'd60; d = with_crc(d);
            host_put(1'b0, 61, d);
            env_defaults; cfg_nd_dly = 2;
            wreg(A_JOB_DESC, {16'h0903, 6'd0, 2'd2, 8'd60});
            run_free(32'h0000_9005, 40000);
            apb_rd(A_FAULT, rd);
            obs_line("looping chain 60 -> 61 -> 60 -> FAULT_INFO cause (0 = still running) / nodes executed", rd[7:0], hs_idx);
            soft_reset_seq(14); host_put(1'b0, 61, dflt_desc(61));
            // (5) START_NODE rejected: job_start pulse; CUR_NODE; IRQ and JOB_DONE_ID after SOFT_RESET
            js0 = js_cnt;
            wreg(A_JOB_DESC, {16'h0904, 6'd0, 2'd0, 8'd90});
            apb_wr(A_SUBMIT, 32'h0000_9006);
            tick(60);
            obs_line("START_NODE 90 rejected: job_start pulses (not specified) / CUR_NODE", js_cnt - js0, cur_node);
            apb_rd(A_IRQ_ST, rd);
            soft_reset_seq(14);
            apb_rd(A_IRQ_ST, rd);
            obs_line("IRQ_STATUS after SOFT_RESET that cleared a latched fault (Spec D.3: SOFT_RESET clears the fault)", rd[7:0], rd);
            apb_rd(A_DONE_ID, rd);
            obs_line("JOB_DONE_ID after SOFT_RESET", rd, rd);
            // (6) CUR_NODE after DONE; SCOREBOARD2 after an engine fault and after a watchdog expiry
            host_put(1'b0, 48, set_next(dflt_desc(48), 8'hFF));
            env_defaults; cfg_nd_dly = 3;
            wreg(A_JOB_DESC, {16'h0905, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
            run_free(32'h0000_9007, 3000);
            obs_line("CUR_NODE after a DONE job whose last node is 48", cur_node, cur_node);
            soft_reset_seq(14); host_put(1'b0, 48, dflt_desc(48));
            env_defaults; cfg_nd_dly = 0; cfg_hang_kind = 0;
            wreg(A_WDOG, 32'd300);
            run_free(32'h0000_9008, 1000);
            apb_rd(A_SB2, rd);
            obs_line("SCOREBOARD2 after a watchdog expiry (busy_count [27:20] / value)", rd[27:20], rd);
            soft_reset_seq(14);
            env_defaults; cfg_nd_dly = 3; cfg_inj_k = 0; cfg_inj_dly = 3; cfg_inj_code = 9;
            wreg(A_WDOG, 32'd4096);
            run_free(32'h0000_9009, 1000);
            apb_rd(A_SB2, rd);
            obs_line("SCOREBOARD2 after an engine node_fault (busy_count [27:20] / value)", rd[27:20], rd);
            soft_reset_seq(14);
            env_defaults;
        end
    endtask

    // ------------------------------------------------------------------ DT11: events with no job running (logged only: out of the engine contract)
    task dt_idle_noise;
        integer i, js0;
        reg [31:0] rd, s0, s1, s2, st;
        begin
            $display("TB_P10_JOB: directed: events without a running job (observation only)");
            setup_run;
            check_clean(T_GEN);
            js0 = js_cnt;
            for (i = 0; i < 24; i = i + 1) begin
                @(negedge clk); node_done = 1'b1; engine_progress = 1'b1; output_retired = i[0];
                @(negedge clk); node_done = 1'b0; engine_progress = 1'b0; output_retired = 1'b1;
                tick(i % 5);
            end
            tick(50);
            apb_rd(A_SB0, s0); apb_rd(A_SB1, s1); apb_rd(A_SB2, s2); apb_rd(A_FAULT, rd); apb_rd(A_IRQ_ST, st);
            obs_line("scoreboard / FAULT_INFO / IRQ_STATUS after 24 node_done + engine_progress pulses with no job (done bits OR / fault / irq)",
                     (s0 | s1 | s2[19:0]), {16'd0, rd[7:0], st[7:0]});
            obs_line("job_start pulses seen while idle", js_cnt - js0, js_cnt - js0);
            // an early node_done during FETCH/CRC of a real job
            env_defaults; cfg_nd_dly = 0;
            wreg(A_JOB_DESC, {16'h0A00, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
            wreg(A_WDOG, 32'd60000);
            mon_trace_en = 2; env_job_begin; job_active = 1'b1; ctx_skip = 1'b1; ctx_live = 1'b0;
            apb_wr(A_SUBMIT, 32'h0000_A001);
            tick(20);
            pulse_node_done;
            tick(400);
            apb_rd(A_SB0, s0); apb_rd(A_SB1, s1); apb_rd(A_FAULT, rd);
            obs_line("node_done before the dispatch handshake: done[63:32] / FAULT_INFO cause (0 = ignored) / handshakes so far",
                     s1, {8'd0, rd[7:0], 8'd0, hs_idx[7:0]});
            job_active = 1'b0; mon_trace_en = 0;
            soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
            wreg(A_WDOG, 32'd4096);
            env_defaults;
        end
    endtask

    // ------------------------------------------------------------------ DT12: the real 84-node bundle (+BUNDLE=<dir with desc.hex / param.hex>)
    // gen_p10_program.py --hex-dir output.  Independent of the script suite: the chain is derived here from the next_node
    // field of the descriptors, the weight bases come from Spec D.3 / D.10.
    reg [127:0] b_d [0:83];
    reg [127:0] b_p [0:83];

    function [11:0] spec_wrow(input integer m);
        begin
            spec_wrow = (m == 0) ? 12'd0 : (m == 1) ? 12'd1018 : (m == 2) ? 12'd1198 : 12'd1347;
        end
    endfunction
    function [19:0] spec_wparam(input integer m);
        begin
            spec_wparam = (m == 0) ? 20'h5FA00 : (m == 1) ? 20'h67140 : (m == 2) ? 20'h694B0 : 20'h6B3A0;
        end
    endfunction

    task dt_bundle(input [8*300-1:0] dir);
        reg [8*320-1:0] path;
        integer m, n, k, pass, mm;
        reg [31:0] rd;
        reg [7:0] cur;
        reg [83:0] chainv;
        reg [15:0] fr;
        reg [7:0] st8;
        begin
            $display("TB_P10_JOB: directed: real 84-node bundle from %0s", dir);
            $sformat(path, "%0s/desc.hex", dir);
            $readmemh(path, b_d);
            $sformat(path, "%0s/param.hex", dir);
            $readmemh(path, b_p);
            hard_reset;
            setup_run;
            for (n = 0; n < 84; n = n + 1) hw_put(1'b0, n, b_d[n]);
            for (n = 0; n < 84; n = n + 1) hw_put(1'b1, n, b_p[n]);
            apb_rd(A_HOST_STAT, rd);
            ck(T_BUNDLE, rd[17:10] === 8'd168 && rd[9:8] === 2'b00, "HOST_STAT: 168 entries written through the APB window, no error, idle");
            apb_rd(A_OWNER, rd);
            ck(T_BUNDLE, rd[4] === 1'b1, "OWNER_STATUS.PARAM_VALID after loading the 84 parameter rows");
            for (pass = 0; pass < 2; pass = pass + 1) begin
                for (mm = 0; mm < 4; mm = mm + 1) begin
                    m = pass ? 3 - mm : mm;
                    env_defaults; cfg_nd_dly = 3 + 9 * mm; cfg_ret_mode = pass; cfg_ret_dly = 5 + 7 * mm;
                    cfg_rdy_mode = pass; cfg_rdy_dly = 2 * mm; cfg_wl_dly = 1 + 5 * mm;
                    k = 0; cur = mfirst(m); chainv = 84'd0;
                    while (cur != 8'hFF && k < 100) begin
                        dtr(k, cur, 2'd2);
                        chainv[cur] = 1'b1;
                        cur = b_d[cur][15:8];
                        k = k + 1;
                    end
                    ck(T_BUNDLE, k == ((m == 0) ? 47 : (m == 1) ? 13 : 12), "bundle chain length of the model (Spec D.10: 47 / 13 / 12 / 12 nodes)");
                    fr = 16'h7000 + pass * 16 + m;
                    st8 = mfirst(m);
                    wreg(A_JOB_DESC, {fr, 6'd0, m[1:0], st8});
                    wreg(A_WROW, {20'd0, spec_wrow(m)});
                    wreg(A_WPARAM, {12'd0, spec_wparam(m)});
                    dj(32'h0000_7100 + pass * 16 + m, 0, 15'd0, 15'h7FFF, k, model_done | chainv, ALLK, 0, 8'd0, 2, 4000 + 700 * k);
                end
            end
            apb_rd(A_SB0, rd); ck_eq(T_BUNDLE, rd, 32'hFFFF_FFFF, "SCOREBOARD0 all 32 bits done after the four model jobs");
            apb_rd(A_SB1, rd); ck_eq(T_BUNDLE, rd, 32'hFFFF_FFFF, "SCOREBOARD1 all 32 bits done after the four model jobs");
            apb_rd(A_SB2, rd); ck_eq(T_BUNDLE, rd, 32'h000F_FFFF, "SCOREBOARD2 done[83:64] all set, busy_count / busy_any / fault_any clear");
            soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
        end
    endtask

    // ------------------------------------------------------------------ DT13: CYCLES beyond 16 bits (Spec D.3: cycles of the job just finished)
    task dt_cycles;
        reg [31:0] rd;
        reg [31:0] cc0, cc1;
        begin
            $display("TB_P10_JOB: directed: CYCLES of a job longer than 65536 cycles");
            setup_run;
            host_put(1'b0, 48, set_next(dflt_desc(48), 8'hFF));
            env_defaults; cfg_nd_dly = 70000; cfg_ep_period = 1000; cfg_ep_count = 0;
            wreg(A_JOB_DESC, {16'h0B00, 6'd0, 2'd1, 8'd47}); wreg(A_WROW, 32'd1018); wreg(A_WPARAM, 32'h0006_7140);
            dtr(0, 8'd47, 2'd2); dtr(1, 8'd48, 2'd2);
            dj(32'h0000_0E10, 0, 15'd0, 15'h7FFF, 2, model_done | bitsr(47, 48), ALLK, 0, 8'd0, 2, 200000);
            apb_rd(A_CYCLES, rd);
            ck(T_CYC, rd > 32'd140000, "CYCLES keeps counting past 16 bits (job of ~140000 cycles)");
            soft_reset_seq(14); check_clean(T_SRST); model_done = 84'd0;
            host_put(1'b0, 48, dflt_desc(48));
            env_defaults;
        end
    endtask

    task dt_all;
        begin
            hard_reset;
            load_default_tables;
            dt_regs;
            dt_hostctrl;
            dt_latch;
            dt_submit_rules;
            dt_watchdog;
            dt_sb2;
            dt_irq;
            dt_srst;
            dt_srst_tight;
            dt_probe;
            dt_idle_noise;
            dt_cycles;
            tick(20);
        end
    endtask


    // ------------------------------------------------------------------ main
    reg [8*300-1:0] sfile [0:5];
    integer n_suites = 0;
    integer si;

    task hard_reset;
        begin
            mon_en = 1'b0;
            ctx_live = 1'b0;
            rst_n = 1'b0;
            tick(6);
            rst_n = 1'b1;
            tick(6);
            mon_en = 1'b1;
            soft_until = cyc + 8;
            sh_jobdesc = 0; sh_wrow = 0; sh_wparam = 0; sh_ctrl = 0;
            env_defaults;
            model_done = 84'd0;
            env_job_begin;
        end
    endtask

    reg [8*300-1:0] sarg;
    reg verbose = 1'b0;
    initial begin : MAIN
        integer k;
        reg [31:0] rd;
        for (k = 0; k < 84; k = k + 1) begin sh_d[k] = 128'd0; sh_p[k] = 128'd0; end
        if ($value$plusargs("SUITE0=%s", sarg)) begin sfile[n_suites] = sarg; n_suites = n_suites + 1; end
        if ($value$plusargs("SUITE1=%s", sarg)) begin sfile[n_suites] = sarg; n_suites = n_suites + 1; end
        if ($value$plusargs("SUITE2=%s", sarg)) begin sfile[n_suites] = sarg; n_suites = n_suites + 1; end
        if ($value$plusargs("SUITE3=%s", sarg)) begin sfile[n_suites] = sarg; n_suites = n_suites + 1; end
        if ($value$plusargs("SUITE4=%s", sarg)) begin sfile[n_suites] = sarg; n_suites = n_suites + 1; end
        if ($value$plusargs("SUITE5=%s", sarg)) begin sfile[n_suites] = sarg; n_suites = n_suites + 1; end
        if ($test$plusargs("FASTFAIL")) fastfail = 1'b1;
        if ($test$plusargs("VERBOSE")) begin verbose = 1'b1; verbose_g = 1'b1; end
        if ($value$plusargs("TRACE_FROM=%d", trace_from)) begin if (!$value$plusargs("TRACE_TO=%d", trace_to)) trace_to = trace_from + 400; end
        tick(2);
        if (!$test$plusargs("NODIRECTED")) dt_all;
        if ($value$plusargs("BUNDLE=%s", sarg)) dt_bundle(sarg);
        // ---- script suites (kind: 0 entry/fault suites, 2 random, 3 bundle - selected by file-name suffix)
        for (si = 0; si < n_suites; si = si + 1) begin
            hard_reset;
            play_suite(sfile[si], (sfile[si][8*6-1:0] == "random") ? 2 : (sfile[si][8*6-1:0] == "bundle") ? 3 : 0);
        end
        tick(40);
        ck(T_PORT, sr_cnt == sr_exp, "ctrl_soft_reset pulses == CTRL.SOFT_RESET writes over the whole run");
        ck(T_APB, apb_viol == 0, "pready/pslverr protocol held for the whole run");
        // ---- report
        $display("TB_P10_JOB: coverage (checks / mismatches per requirement tag)");
        for (k = 0; k < T_NTAG; k = k + 1)
            $display("TB_P10_JOB:   %0s checks=%0d errors=%0d", tag_name[k], tag_chk[k], tag_err[k]);
        $display("TB_P10_JOB: OBSERVE done bit of a node that faulted before its dispatch (it was 1 before the job): cleared=%0d kept=%0d (Spec D.11 silent)",
                 obs_unk_clr, obs_unk_stale);
        $display("TB_P10_JOB: warnings=%0d observations=%0d", warns, observes);
        if (errors == 0) $display("TB_P10_JOB: PASS checks=%0d errors=0", checks);
        else begin
            $display("TB_P10_JOB: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_JOB: FAIL");
        end
        $finish;
    end

    initial begin
        #300000000;
        $display("TB_P10_JOB: FAIL global timeout");
        $fatal(1, "TB_P10_JOB: FAIL timeout");
    end
endmodule
