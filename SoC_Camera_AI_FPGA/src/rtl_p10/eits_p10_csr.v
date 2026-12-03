// eits_p10_csr - ENGINE CSR file, P10 job lifecycle, scoreboard, fault and IRQ.
//
// Implements the frozen P0 CSR map at base 0xE800_0000 (12-bit offsets):
//   0x000..0x044  V0.9 registers kept for compatibility
//   0x050..0x07C  P10 program/parameter/scoreboard/owner/watchdog/DMA/IRQ
//   0x080..0x08C  CR-P0-01 APB host-load window
//   0x090,0x094   CR-P0-10 WROW_BASE / WPARAM_BASE
//   0x098,0x09C   WP6 PERF_IDX / PERF_DATA (R-EX-10 per-node cycles; not in Spec D.3)
//
// The APB slave is zero-wait-state (PREADY is always high) and is intended to
// sit behind eits_apb_cdc exactly like eits_engine_top.  The descriptor and
// parameter reads go to eits_p10_prog_store; the CRC-8 check runs on a
// dedicated 120-bit engine so no long XOR chain is in the APB path.
//
// Job lifecycle (one job at a time):
//   IDLE -> FETCH -> CRC -> DECODE -> DEP -> OWNER -> DISPATCH -> COMMIT
//        -> DONE (or FAULT from any state)
//
// CR-P0-07/10 job entry (Spec D.3, D.11): JOB_SUBMIT latches JOB_DESC
// {FRAME_ID[31:16], 6'b0, MODEL[9:8], START_NODE[7:0]}, WROW_BASE and
// WPARAM_BASE, sets CUR_NODE <- START_NODE and runs the next_node chain to
// 0xFF.  The scoreboard `done` bit of a node is held clear while the job
// executes that node (CUR_NODE) and is set at COMMIT; bits of nodes outside
// the chain keep their value (only CTRL.SOFT_RESET or reset clear them).
// START_NODE >= PROG_COUNT raises FAULT 0x01 at submit.
//
// The sequencer in P8-02 adds weight reload and output commit policy; this
// block already exposes `commit_ready`, `engine_progress`, owner grant and the
// full 84-bit done/busy/fault scoreboard so it can be reused unchanged.
//
// Fix round (review of lane C) and work package WP6 (design contract S1.4):
//   * additions: disp_dep_a / disp_dep_b / disp_next (descriptor fields 93:86,
//     85:78, 15:8, valid with the other disp_* fields), wd_limit (= WATCHDOG),
//     perf_valid / perf_node / perf_cycles (per-node cycle store of 84 x 32 bit)
//     read through PERF_IDX (0x098, RW [6:0]) and PERF_DATA (0x09C, RO);
//   * job_start never falls inside the datapath reset window that follows
//     CTRL.SOFT_RESET / reset (it is held back JOB_START_HOLD clocks), and it is
//     not emitted for a START_NODE that FAULTs at submit;
//   * job_id / OWNER_STATUS.owner_tag change only when a submit is accepted;
//   * node_fault is taken in every active state (FETCH..COMMIT);
//   * watchdog: the CRC engine counts as progress and an FSM event (owner grant,
//     engine fault, owner violation) beats a coincident expiry;
//   * the done bit of the node CUR_NODE moves to clears in the same clock;
//   * every FSM fault clears the busy bit.
module eits_p10_csr #(
    parameter integer CLK_MHZ = 100,
    // Clocks after CTRL.SOFT_RESET (and after reset) during which job_start is
    // held back: must exceed the datapath reset stretch of eits_p10_dp_reset
    // (STRETCH = 8) so the one-clock pulse is not lost inside the reset window.
    parameter integer JOB_START_HOLD = 16,
    parameter integer OMIT_SCORE_BUSY_FAULT = 0
) (
    input  wire         clk,
    input  wire         rst_n,

    // APB slave
    input  wire         psel,
    input  wire         penable,
    input  wire         pwrite,
    input  wire [11:0]  paddr,
    input  wire [31:0]  pwdata,
    output reg  [31:0]  prdata,
    output reg          pready,
    output reg          pslverr,

    // descriptor / parameter store
    output wire         desc_req,
    input  wire         desc_ready,
    output wire [6:0]   desc_idx,
    input  wire         desc_valid,
    input  wire [127:0] desc_data,
    input  wire [83:0]  desc_written,
    output wire         param_req,
    input  wire         param_ready,
    output wire [6:0]   param_idx,
    /* verilator lint_off UNUSEDSIGNAL */
    input  wire         param_valid,
    /* verilator lint_on UNUSEDSIGNAL */
    input  wire [127:0] param_data,
    input  wire [83:0]  param_written,
    input  wire         param_all_valid,

    // node dispatch
    output wire         disp_valid,
    input  wire         disp_ready,
    output wire [7:0]   disp_node,
    output wire [7:0]   disp_layer,
    output wire [3:0]   disp_op,
    output wire [3:0]   disp_profile,
    output wire [7:0]   disp_flags,
    output wire         disp_src_arena,
    output wire         disp_dst_arena,
    output wire         disp_src_b_arena,
    output wire [7:0]   disp_c,
    output wire [9:0]   disp_h,
    output wire [9:0]   disp_w,
    output wire [6:0]   disp_k,
    output wire [4:0]   disp_g,
    output wire [9:0]   disp_tile_count,
    output wire [7:0]   disp_param_idx,
    output wire [31:0]  disp_param_w0,
    output wire [31:0]  disp_param_w1,
    output wire [31:0]  disp_param_w2,
    output wire [31:0]  disp_param_w3,
    input  wire         node_done,
    input  wire         node_fault,
    input  wire [7:0]   ext_fault_code,
    input  wire         engine_progress,
    input  wire         commit_ready,

    // owner / quiescence
    input  wire         owner_grant,
    input  wire         quiescent,
    output wire         owner_req,
    output wire         owner_active,

    // status inputs
    input  wire         weight_valid,
    input  wire         dma_owner,
    input  wire         output_pending,
    input  wire [31:0]  dma_status,

    // IRQ sources (level inputs from the rest of the SoC)
    input  wire         dma_done,
    input  wire         dma_error,
    input  wire         cam_frame,
    input  wire         vid_shell,
    input  wire         spool_event,

    // IRQ outputs: PLIC source 4..11 is packed into plic_irq[7:0]
    output wire         irq,
    output wire         irq_done,
    output wire         irq_fault,
    output wire         irq_watchdog,
    output wire [7:0]   plic_irq,

    // observable status
    output wire [14:0]  fault_info,
    output wire [7:0]   cur_node,
    output wire [83:0]  score_done,
    output wire [83:0]  score_busy,
    output wire [83:0]  score_fault,
    output wire [31:0]  owner_status,
    output wire [31:0]  prog_base,
    output wire [31:0]  param_base,
    output wire [7:0]   prog_count,
    output wire [7:0]   param_count,
    output wire         busy,

    // CR-P0-01 APB host-load window (to eits_p10_prog_store)
    output reg          host_valid,
    output reg          host_is_param,
    output reg  [6:0]   host_index,
    output wire [127:0] host_wdata,

    // CR-P0-07 / CR-P0-10 job context, latched when JOB_SUBMIT is accepted and
    // stable until the next accepted submit.  `job_start` is a one-cycle pulse
    // in the cycle after the latch; the job_* values are valid from then on.
    output wire         job_start,
    output wire [7:0]   job_start_node,
    output wire [1:0]   job_model,
    output wire [15:0]  job_frame_id,
    output wire [11:0]  job_wrow_base,
    output wire [19:0]  job_wparam_base,
    output wire [31:0]  job_id,
    // Per-dispatch absolute weight addressing (valid with disp_valid): first
    // 192 B weight row index and byte offset of the node's group-0 record,
    // both relative to the weight stage base (Spec D.3 WROW_BASE/WPARAM_BASE).
    output wire [12:0]  disp_wrow_abs,
    output wire [20:0]  disp_wparam_off,
    // One-cycle pulse when CTRL.SOFT_RESET is executed.
    output wire         ctrl_soft_reset,

    // WP6 / contract S1.4 additions.  disp_dep_a/b (descriptor 93:86, 85:78) and
    // disp_next (descriptor 15:8, 0xFF = last node of the chain) are valid with
    // the other disp_* fields; wd_limit is the WATCHDOG register; the datapath
    // reports the cycles of every node (dispatch handshake to node_done) with a
    // one-cycle perf_valid pulse, stored for PERF_IDX / PERF_DATA.
    output wire [7:0]   disp_dep_a,
    output wire [7:0]   disp_dep_b,
    output wire [7:0]   disp_next,
    output wire [31:0]  wd_limit,
    input  wire         perf_valid,
    input  wire [7:0]   perf_node,
    input  wire [31:0]  perf_cycles
);
    localparam [31:0] ID_VALUE      = 32'h4549_5453;
    localparam [31:0] VERSION_VALUE = 32'h0001_1000;
    // [0]=selftest 0, [1]=DMA_SEQ, [2]=FULL_GRAPH, [15:8]=N_PE=12,
    // [19:16]=K_MAX saturated marker (0xF; full K is in the descriptor),
    // [27:24]=PIX_MAX=8.
    localparam [31:0] CAPS_VALUE    = 32'h080F_0C06;

    localparam [3:0] S_IDLE = 4'd0, S_FETCH = 4'd1, S_CRC = 4'd2, S_DECODE = 4'd3,
                     S_DECODE2 = 4'd4, S_DEP = 4'd5, S_DEP2 = 4'd6, S_OWNER = 4'd7,
                     S_DISPATCH = 4'd8, S_COMMIT = 4'd9, S_DONE = 4'd10, S_FAULT = 4'd11;

    reg  [3:0]  state;
    reg  [3:0]  state_prev;
    reg  [31:0] cycle_cnt;
    reg  [31:0] job_cycles;

    reg         ctrl_enable;
    reg         ctrl_irq_en;
    reg         job_submit_q;
    reg         soft_reset_q;
    reg  [31:0] job_desc_r;      // JOB_DESC (0x010); [15:10] reserved, always 0
    reg  [11:0] wrow_base_r;     // WROW_BASE (0x090)
    reg  [19:0] wparam_base_r;   // WPARAM_BASE (0x094)
    reg  [31:0] job_id_r;
    reg  [31:0] job_done_id;
    reg  [31:0] job_done_cycles;

    // job context latched at the accepted JOB_SUBMIT
    reg         job_start_q;
    reg         job_start_pend;  // job_start waits for the end of the datapath reset window
    reg  [7:0]  hold_cnt;        // clocks left of that window (after SOFT_RESET / reset)
    reg  [31:0] submit_code_r;   // JOB_SUBMIT code written, taken as job id when accepted
    reg  [7:0]  job_start_r;
    reg  [1:0]  job_model_r;
    reg  [15:0] job_frame_r;
    reg  [11:0] job_wrow_r;
    reg  [19:0] job_wparam_r;
    reg  [6:0]  chain_cnt_r;     // nodes committed by the running job

    // per-node cycle store (R-EX-10): latest dispatch-to-node_done cycles of every
    // node; not cleared by CTRL.SOFT_RESET (measurement data, outside the datapath
    // reset of contract S1.3), cleared by reset (valid bits)
    reg  [6:0]  perf_idx_r;      // PERF_IDX (0x098)
    reg  [83:0] perf_vld_r;      // node n has been measured since reset
    // MR-3: 32 x 84 = 2,688 bits >= 380 x ceil(32/36) = 380 bits, so an explicit BSRAM.
    (* syn_ramstyle = "block_ram" *) reg [31:0] perf_mem [0:83] /* synthesis syn_ramstyle="block_ram" */;
    reg  [31:0] perf_rd_q;       // synchronous read register of perf_mem
    reg  [31:0] perf_byp_q;      // write data of the cycle the read register was sampled
    reg         perf_byp_v;      // that write targeted perf_idx_r

    reg  [31:0] prog_base_r;
    reg  [31:0] param_base_r;
    reg  [7:0]  prog_count_r;
    reg  [7:0]  param_count_r;
    reg  [31:0] watchdog_r;
    reg  [31:0] watchdog_m1_r;
    reg  [31:0] irq_mask_r;
    reg  [31:0] st_cfg_r;

    // CR-P0-01 host-load window
    reg  [6:0]  host_idx_r;
    reg         host_is_param_r;
    reg         host_auto_inc;
    reg  [1:0]  host_phase;
    reg  [31:0] host_w0, host_w1, host_w2, host_w3_q;
    reg         host_w0_valid_q;
    assign host_wdata = {host_w3_q, host_w2, host_w1, host_w0};
    reg         host_error_r;
    reg  [7:0]  host_written_count;
    reg         host_irq_en_r;

    reg  [7:0]  cur_node_r;
    reg  [83:0] cur_node_oh_r;
    reg  [6:0]  epoch_r;
    reg  [83:0] score_done_r;
    reg  [83:0] score_busy_r;
    reg  [83:0] score_fault_r;
    reg         score_busy_any_r;
    reg         score_fault_any_r;
    function [83:0] oh84;
        input [6:0] idx;
        begin
            oh84 = (idx < 7'd84) ? (84'd1 << idx) : 84'd0;
        end
    endfunction
    wire [83:0] cur_node_oh_w = (OMIT_SCORE_BUSY_FAULT != 0) ? oh84(cur_node_r[6:0]) : cur_node_oh_r;
    reg  [14:0] fault_info_r;
    reg  [7:0]  irq_status_r;
    reg  [31:0] wd_cnt;

    reg         fetch_issued;     // descriptor read issued for CUR_NODE
    reg         desc_got;         // descriptor latched
    reg         pfetch_issued;    // parameter read issued (through param_idx)
    reg         dispatched;
    reg         decode_ok_r;
    reg         cur_desc_written_r, cur_param_written_r;
    reg         dep_ok_r;
    reg         decode_dep_bad_r;
    reg  [7:0]  decode_cause_r;
    reg  [127:0] desc_latched;

    reg  dma_done_d, dma_error_d, cam_frame_d, vid_shell_d, spool_d;

    // ---------------------------------------------------------------- decoded descriptor
    wire [7:0]  d_node       = desc_latched[127:120];
    wire [7:0]  d_layer      = desc_latched[119:112];
    wire [3:0]  d_op         = desc_latched[111:108];
    wire [3:0]  d_profile    = desc_latched[107:104];
    wire [7:0]  d_flags      = desc_latched[103:96];
    wire        d_src_arena  = desc_latched[95];
    wire        d_dst_arena  = desc_latched[94];
    wire [7:0]  d_dep_a      = desc_latched[93:86];
    wire [7:0]  d_dep_b      = desc_latched[85:78];
    wire        d_src_b_arena= desc_latched[77];
    wire [7:0]  d_param_idx  = desc_latched[76:69];
    wire [4:0]  d_reserved   = desc_latched[68:64];
    wire [7:0]  d_c          = desc_latched[63:56];
    wire [9:0]  d_h          = desc_latched[55:46];
    wire [9:0]  d_w          = desc_latched[45:36];
    wire [5:0]  d_k_field    = desc_latched[35:30];
    wire [6:0]  d_k          = {1'b0, d_k_field} + 7'd1;
    wire [3:0]  d_g          = desc_latched[29:26];
    wire [9:0]  d_tile_count = desc_latched[25:16];
    wire [7:0]  d_next       = desc_latched[15:8];
    wire [7:0]  d_checksum   = desc_latched[7:0];

    // eits_p10_prog_store registers param_data on param_req and holds it steady until next fetch.
    wire [31:0] p_w0 = param_data[31:0];
    wire [31:0] p_w1 = param_data[63:32];
    wire [31:0] p_w2 = param_data[95:64];
    wire [31:0] p_w3 = param_data[127:96];

    wire desc_bad = !cur_desc_written_r || !cur_param_written_r ||
                    (d_op > 4'd6) || (d_profile > 4'd7) ||
                    (d_reserved != 5'd0) ||
                    (d_next != 8'hFF && d_next >= prog_count_r) ||
                    (d_next == cur_node_r) ||
                    (d_param_idx >= param_count_r);
    // ICD D.1: C = 1..128 (the 8-bit field can carry up to 255), H/W = 1..960,
    // G = 1..11, tile_count = 1..480; violations raise FAULT 0x02.
    wire shape_bad = (d_c == 8'd0) || (d_c > 8'd128) ||
                     (d_h == 10'd0) || (d_h > 10'd960) ||
                     (d_w == 10'd0) || (d_w > 10'd960) ||
                     (d_g == 4'd0) || (d_g > 4'd11) ||
                     (d_tile_count == 10'd0) || (d_tile_count > 10'd480);

    // ---------------------------------------------------------------- CRC
    reg         crc_start;
    wire        crc_busy;
    wire        crc_done;
    wire [7:0]  crc_value;

    eits_p10_crc8_120 u_crc (
        .clk(clk), .rst_n(rst_n),
        .start(crc_start), .data(desc_latched[127:8]),
        .busy(crc_busy), .done(crc_done), .crc(crc_value)
    );

    // ---------------------------------------------------------------- request wires
    // The descriptor is read at CUR_NODE.  The parameter word is read through the
    // descriptor's param_idx (ICD D.1: index into the parameter table) while the
    // 120-clock CRC runs; an out-of-range param_idx is faulted in DECODE.
    wire fetch_now  = (state == S_FETCH) && !fetch_issued && desc_ready;
    wire pfetch_now = (state == S_CRC) && !pfetch_issued && param_ready;
    assign desc_req  = fetch_now;
    assign param_req = pfetch_now;
    assign desc_idx  = cur_node_r[6:0];
    assign param_idx = (d_param_idx < 8'd84) ? d_param_idx[6:0] : 7'd0;

    // ---------------------------------------------------------------- dependency checks
    wire dep_a_none = (d_dep_a == 8'hFF);
    wire dep_b_none = (d_dep_b == 8'hFF);
    wire [6:0] dep_a_idx = (d_dep_a < 8'd84) ? d_dep_a[6:0] : 7'd0;
    wire [6:0] dep_b_idx = (d_dep_b < 8'd84) ? d_dep_b[6:0] : 7'd0;
    wire dep_a_ok = dep_a_none || ((d_dep_a < 8'd84) && score_done_r[dep_a_idx]);
    wire dep_b_ok = dep_b_none || ((d_dep_b < 8'd84) && score_done_r[dep_b_idx]);
    wire dep_idx_ok = (dep_a_none || (d_dep_a < prog_count_r)) &&
                      (dep_b_none || (d_dep_b < prog_count_r));
    // A dependency on the node itself needs no check of its own: the done bit of
    // CUR_NODE is held clear from the clock CUR_NODE moves to it until COMMIT, so
    // dep_a_ok / dep_b_ok are false and DEP2 raises FAULT 0x05.

    // ---------------------------------------------------------------- dispatch
    assign disp_valid      = (state == S_DISPATCH) && !dispatched;
    assign disp_node       = d_node;
    assign disp_layer      = d_layer;
    assign disp_op         = d_op;
    assign disp_profile    = d_profile;
    assign disp_flags      = d_flags;
    assign disp_src_arena  = d_src_arena;
    assign disp_dst_arena  = d_dst_arena;
    assign disp_src_b_arena= d_src_b_arena;
    assign disp_c          = d_c;
    assign disp_h          = d_h;
    assign disp_w          = d_w;
    assign disp_k          = d_k;
    assign disp_g          = {1'b0, d_g};
    assign disp_tile_count = d_tile_count;
    assign disp_param_idx  = d_param_idx;
    assign disp_param_w0   = p_w0;
    assign disp_param_w1   = p_w1;
    assign disp_param_w2   = p_w2;
    assign disp_param_w3   = p_w3;
    assign disp_dep_a      = d_dep_a;
    assign disp_dep_b      = d_dep_b;
    assign disp_next       = d_next;
    assign wd_limit        = watchdog_r;
    assign owner_req       = (state == S_OWNER);
    assign owner_active    = (state == S_OWNER) || (state == S_DISPATCH) || (state == S_COMMIT);

    // ---------------------------------------------------------------- status
    wire busy_now = (state != S_IDLE) && (state != S_DONE) && (state != S_FAULT);
    wire quiescent_now = ((state == S_IDLE) || (state == S_DONE)) && !dispatched;
    // fault_any: a fault is latched.  Engine node faults set the node's bit in
    // score_fault_r; faults found by this FSM (descriptor, checksum, dependency,
    // owner, watchdog, START_NODE) leave it in S_FAULT until CTRL.SOFT_RESET.
    wire fault_any = ((OMIT_SCORE_BUSY_FAULT != 0) ? score_fault_any_r : (|score_fault_r)) || (state == S_FAULT);
    wire busy_any  = (OMIT_SCORE_BUSY_FAULT != 0) ? score_busy_any_r : (|score_busy_r);
    // SCOREBOARD2.busy_count: number of nodes with the busy bit set.  The job
    // FSM is serial (the busy bit is set at the dispatch handshake and cleared
    // at node_done/node_fault before the next node is fetched), so at most one
    // bit of score_busy_r is ever set and the population count equals busy_any.
    wire [7:0] busy_count = {7'd0, busy_any};

    // CR-P0-07 / CR-P0-10 exports
    assign job_start       = job_start_q;
    assign job_start_node  = job_start_r;
    assign job_model       = job_model_r;
    assign job_frame_id    = job_frame_r;
    assign job_wrow_base   = job_wrow_r;
    assign job_wparam_base = job_wparam_r;
    assign job_id          = job_id_r;
    assign ctrl_soft_reset = soft_reset_q;
    // param word 2: [9:0] weight_row_base, [31:20] param_base (16 B units)
    assign disp_wrow_abs   = {1'b0, job_wrow_r} + {3'd0, p_w2[9:0]};
    assign disp_wparam_off = {1'b0, job_wparam_r} + {5'd0, p_w2[31:20], 4'd0};

    assign fault_info  = fault_info_r;
    assign cur_node    = cur_node_r;
    assign score_done  = score_done_r;
    assign score_busy  = (OMIT_SCORE_BUSY_FAULT != 0) ? 84'd0 : score_busy_r;
    assign score_fault = (OMIT_SCORE_BUSY_FAULT != 0) ? 84'd0 : score_fault_r;
    assign prog_base   = prog_base_r;
    assign param_base  = param_base_r;
    assign prog_count  = prog_count_r;
    assign busy        = busy_now;
    assign param_count = param_count_r;

    assign owner_status = {8'd0, job_id_r[7:0], epoch_r, fault_any, busy_any,
                           output_pending, weight_valid, param_all_valid,
                           quiescent_now, (!owner_active && !dma_owner), dma_owner,
                           owner_active};

    assign plic_irq = irq_status_r & irq_mask_r[7:0];
    assign irq_done = plic_irq[0];
    assign irq_fault = plic_irq[1];
    assign irq_watchdog = plic_irq[6];
    assign irq = (|plic_irq) & ctrl_irq_en;

    // ---------------------------------------------------------------- watchdog activity
    wire evt_dma_done  = dma_done   & ~dma_done_d;
    wire evt_dma_error = dma_error  & ~dma_error_d;
    wire evt_cam_frame = cam_frame  & ~cam_frame_d;
    wire evt_vid_shell = vid_shell  & ~vid_shell_d;
    wire evt_spool     = spool_event & ~spool_d;

    wire disp_handshake = disp_valid & disp_ready;
    wire active = (state == S_FETCH) || (state == S_CRC) || (state == S_DECODE) ||
                  (state == S_DECODE2) || (state == S_DEP) || (state == S_DEP2) ||
                  (state == S_OWNER) || (state == S_DISPATCH) || (state == S_COMMIT);
    // FSM events that act in this very clock; each one is also watchdog progress
    // so that an expiry in the same clock cannot replace the real cause or take
    // back a grant (a stall that ends at the threshold is not a fault).
    wire fetch_go     = (state == S_FETCH) && desc_got && !crc_busy;  // FETCH -> CRC
    wire owner_go     = (state == S_OWNER) && owner_grant && quiescent;
    wire fault_in     = active && node_fault;             // engine fault: every active state
    wire submit_busy  = job_submit_q && active;           // JOB_SUBMIT while a job runs
    // The CRC engine always finishes within 120 clocks (also an aborted one after
    // a SOFT_RESET, which FETCH waits for), so its activity is progress: WATCHDOG
    // values below the CRC time are valid.
    wire event_now = (state != state_prev) || desc_valid || param_valid || crc_done ||
                     crc_busy || node_done || disp_handshake ||
                     ((state == S_COMMIT) && commit_ready) || engine_progress ||
                     fetch_go || owner_go || fault_in || submit_busy;
    // nodes committed by this job including the one being committed now
    wire [7:0] chain_len = {1'b0, chain_cnt_r} + 8'd1;

    // Precompute watchdog expiry outside nested if so synthesis infers fast ALU carry chains.
    (* syn_keep = 1 *) wire [32:0] wd_diff_w         = {1'b0, wd_cnt} - {1'b0, watchdog_m1_r};
    (* syn_keep = 1 *) wire        watchdog_expired_w = !wd_diff_w[32];
    (* syn_keep = 1 *) wire [31:0] wd_cnt_inc_w = wd_cnt + 32'd1;

    // ---------------------------------------------------------------- per-node cycle store
    // The datapath pulses perf_valid with the node id and the dispatch-to-node_done
    // cycles; a node id outside the 84-node program is ignored.  The store is a
    // synchronous-read BSRAM: perf_mem is read every clock into perf_rd_q, which the APB
    // read mux uses in the access phase (the preceding setup phase is the read cycle, so
    // PREADY stays high and the access-phase readback timing is unchanged).  perf_byp_*
    // keeps the old same-clock read-during-write result when a measurement of the
    // selected node lands in that setup cycle.  Valid bits keep a node that was never
    // measured at 0 so reads are never X.
    wire        perf_wr     = perf_valid && (perf_node < 8'd84);
    wire        perf_rd_ok  = (perf_idx_r < 7'd84);
    wire [31:0] perf_data   = (perf_rd_ok && perf_vld_r[perf_idx_r]) ?
                              (perf_byp_v ? perf_byp_q : perf_rd_q) : 32'd0;
    wire [6:0]  next_node_idx = ((state == S_IDLE) || (state == S_DONE)) ? job_desc_r[6:0] : d_next[6:0];
    wire [83:0] next_node_oh  = oh84(next_node_idx);

    always @(posedge clk) begin
        if (perf_wr) perf_mem[perf_node[6:0]] <= perf_cycles;
        if (psel && !pwrite && (paddr == 12'h09C))
            perf_rd_q <= perf_mem[perf_idx_r];
        perf_byp_q <= perf_cycles;
        perf_byp_v <= perf_wr && (perf_node[6:0] == perf_idx_r);
    end

    // ---------------------------------------------------------------- APB read mux
    always @(*) begin
        prdata = 32'd0;
        case (paddr)
            12'h000: prdata = ID_VALUE;
            12'h004: prdata = {29'd0, ctrl_irq_en, 1'b0, ctrl_enable};
            12'h008: prdata = {24'd0, (state == S_DONE), ctrl_enable,
                               (state == S_FAULT), 1'b0, weight_valid,
                               owner_active, quiescent_now, busy_now};
            12'h00C: prdata = {24'd0, irq_status_r};
            12'h010: prdata = job_desc_r;
            12'h014: prdata = 32'd0;
            12'h018: prdata = job_done_id;
            12'h01C: prdata = {17'd0, fault_info_r};
            12'h020: prdata = job_done_cycles;
            12'h024: prdata = VERSION_VALUE;
            12'h028: prdata = CAPS_VALUE;
            12'h02C: prdata = {16'd0, CLK_MHZ[15:0]};
            12'h030: prdata = cycle_cnt;
            12'h040: prdata = st_cfg_r;
            12'h044: prdata = 32'd0;
            12'h050: prdata = prog_base_r;
            12'h054: prdata = {24'd0, prog_count_r};
            12'h058: prdata = {24'd0, cur_node_r};
            12'h05C: prdata = score_done_r[31:0];
            12'h060: prdata = score_done_r[63:32];
            // ICD D.3: [19:0] done[83:64], [27:20] busy_count, [28] busy_any,
            // [29] fault_any, [31:30] 0
            12'h064: prdata = {2'd0, fault_any, busy_any, busy_count,
                               score_done_r[83:64]};
            12'h068: prdata = owner_status;
            12'h06C: prdata = watchdog_r;
            12'h070: prdata = dma_status;
            12'h074: prdata = irq_mask_r;
            12'h078: prdata = param_base_r;
            12'h07C: prdata = {24'd0, param_count_r};
            12'h080: prdata = {23'd0, host_auto_inc, host_is_param_r, host_idx_r};
            12'h084: prdata = host_w0_valid_q ? host_w0 : 32'd0;
            12'h088: prdata = {14'd0, host_written_count, host_error_r,
                               (host_phase != 2'd0) || host_valid,
                               host_is_param_r, host_idx_r};
            // [1] irq_en reads back at the bit it is written at; [0] flush and
            // [2] soft_reset are command bits and read 0, so a firmware
            // read-modify-write cannot re-trigger them.
            12'h08C: prdata = {30'd0, host_irq_en_r, 1'b0};
            12'h090: prdata = {20'd0, wrow_base_r};
            12'h094: prdata = {12'd0, wparam_base_r};
            // R-EX-10 per-node cycles: PERF_IDX selects the node, PERF_DATA reads
            // its latest cycle count (0 = never measured or index >= 84)
            12'h098: prdata = {25'd0, perf_idx_r};
            12'h09C: prdata = perf_data;
            default: prdata = 32'd0;
        endcase
    end

    always @(posedge clk) begin
        if (!rst_n) begin
            state          <= S_IDLE;
            state_prev     <= S_IDLE;
            cycle_cnt      <= 32'd0;
            job_cycles     <= 32'd0;
            ctrl_enable    <= 1'b0;
            ctrl_irq_en    <= 1'b0;
            job_submit_q   <= 1'b0;
            soft_reset_q   <= 1'b0;
            job_desc_r     <= 32'd0;
            wrow_base_r    <= 12'd0;
            wparam_base_r  <= 20'd0;
            job_id_r       <= 32'd0;
            submit_code_r  <= 32'd0;
            job_start_q    <= 1'b0;
            job_start_pend <= 1'b0;
            hold_cnt       <= JOB_START_HOLD[7:0];
            perf_idx_r     <= 7'd0;
            perf_vld_r     <= 84'd0;
            job_start_r    <= 8'd0;
            job_model_r    <= 2'd0;
            job_frame_r    <= 16'd0;
            job_wrow_r     <= 12'd0;
            job_wparam_r   <= 20'd0;
            chain_cnt_r    <= 7'd0;
            job_done_id    <= 32'd0;
            job_done_cycles<= 32'd0;
            prog_base_r    <= 32'd0;
            param_base_r   <= 32'd0;
            prog_count_r   <= 8'd84;
            param_count_r  <= 8'd84;
            watchdog_r     <= 32'd4096;
            watchdog_m1_r  <= 32'd4095;
            irq_mask_r     <= 32'h0000_00FF;
            st_cfg_r       <= 32'd0;
            host_idx_r     <= 7'd0;
            host_is_param_r<= 1'b0;
            host_auto_inc  <= 1'b0;
            host_phase     <= 2'd0;
            host_w0_valid_q <= 1'b0;
            host_error_r   <= 1'b0;
            host_written_count <= 8'd0;
            host_irq_en_r  <= 1'b0;
            host_valid     <= 1'b0;
            host_is_param  <= 1'b0;
            host_index     <= 7'd0;
            cur_node_r     <= 8'd0;
            cur_node_oh_r  <= 84'd0;
            epoch_r        <= 7'd0;
            score_done_r   <= 84'd0;
            score_busy_r   <= 84'd0;
            score_fault_r  <= 84'd0;
            score_busy_any_r  <= 1'b0;
            score_fault_any_r <= 1'b0;
            fault_info_r   <= 15'd0;
            irq_status_r   <= 8'd0;
            wd_cnt         <= 32'd0;
            fetch_issued   <= 1'b0;
            desc_got       <= 1'b0;
            pfetch_issued  <= 1'b0;
            dispatched     <= 1'b0;
            decode_ok_r    <= 1'b0;
            cur_desc_written_r <= 1'b0;
            cur_param_written_r <= 1'b0;
            dep_ok_r       <= 1'b0;
            decode_dep_bad_r <= 1'b0;
            decode_cause_r <= 8'd0;
            crc_start      <= 1'b0;
            pready         <= 1'b1;
            pslverr        <= 1'b0;
            dma_done_d     <= 1'b0;
            dma_error_d    <= 1'b0;
            cam_frame_d    <= 1'b0;
            vid_shell_d    <= 1'b0;
            spool_d        <= 1'b0;
        end else begin
            cycle_cnt  <= cycle_cnt + 32'd1;
            state_prev <= state;
            crc_start  <= 1'b0;
            job_submit_q <= 1'b0;
            job_start_q  <= 1'b0;
            soft_reset_q <= 1'b0;
            pready <= 1'b1;
            pslverr <= 1'b0;
            host_valid <= 1'b0;

            dma_done_d  <= dma_done;
            dma_error_d <= dma_error;
            cam_frame_d <= cam_frame;
            vid_shell_d <= vid_shell;
            spool_d     <= spool_event;

            // ---------------- APB writes
            if (psel && penable && pwrite) begin
                case (paddr)
                    12'h004: begin
                        ctrl_enable <= pwdata[0];
                        ctrl_irq_en <= pwdata[2];
                        if (pwdata[1]) soft_reset_q <= 1'b1;
                    end
                    12'h00C: irq_status_r <= irq_status_r & ~pwdata[7:0];
                    // CR-P0-07: [7:0] START_NODE, [9:8] MODEL, [15:10] reserved
                    // (write ignored, reads 0), [31:16] FRAME_ID
                    12'h010: job_desc_r <= {pwdata[31:16], 6'd0, pwdata[9:0]};
                    // The code becomes the job id (OWNER_STATUS.owner_tag, job_id,
                    // JOB_DONE_ID) only if the FSM accepts the submit.
                    12'h014: if (pwdata != 32'd0) begin
                                 submit_code_r <= pwdata;
                                 job_submit_q <= 1'b1;
                             end
                    12'h040: st_cfg_r <= pwdata;
                    12'h050: prog_base_r <= pwdata;
                    12'h054: prog_count_r <= (pwdata[7:0] == 8'd0) ? 8'd1 :
                                             (pwdata[7:0] > 8'd84) ? 8'd84 : pwdata[7:0];
                    12'h06C: begin
                        watchdog_r    <= (pwdata == 32'd0) ? 32'd1 : pwdata;
                        watchdog_m1_r <= (pwdata <= 32'd1) ? 32'd0 : (pwdata - 32'd1);
                    end
                    12'h074: irq_mask_r <= pwdata;
                    12'h078: param_base_r <= pwdata;
                    12'h07C: param_count_r <= (pwdata[7:0] == 8'd0) ? 8'd1 :
                                              (pwdata[7:0] > 8'd84) ? 8'd84 : pwdata[7:0];
                    12'h080: begin
                        if (pwdata[9]) begin
                            host_idx_r      <= 7'd0;
                            host_is_param_r <= 1'b0;
                            host_auto_inc   <= 1'b0;
                        end else begin
                            host_idx_r      <= pwdata[6:0];
                            host_is_param_r <= pwdata[7];
                            host_auto_inc   <= pwdata[8];
                            if (pwdata[6:0] > 7'd83) host_error_r <= 1'b1;
                        end
                    end
                    12'h084: begin
                        if (host_idx_r > 7'd83) begin
                            host_error_r <= 1'b1;
                            host_phase   <= 2'd0;
                            host_w0 <= 32'd0; host_w1 <= 32'd0;
                            host_w2 <= 32'd0;
                            host_w0_valid_q <= 1'b0;
                        end else begin
                            case (host_phase)
                                2'd0: begin host_w0 <= pwdata; host_w0_valid_q <= 1'b1; host_phase <= 2'd1; end
                                2'd1: begin host_w1 <= pwdata; host_phase <= 2'd2; end
                                2'd2: begin host_w2 <= pwdata; host_phase <= 2'd3; end
                                2'd3: begin
                                    host_w3_q       <= pwdata;
                                    host_index      <= host_idx_r;
                                    host_is_param   <= host_is_param_r;
                                    host_valid      <= 1'b1;
                                    host_phase      <= 2'd0;
                                    host_written_count <= host_written_count + 8'd1;
                                    if (host_auto_inc)
                                        host_idx_r <= (host_idx_r == 7'd83) ? 7'd0
                                                                           : host_idx_r + 7'd1;
                                end
                            endcase
                        end
                    end
                    12'h08C: begin
                        if (pwdata[0]) begin
                            host_phase <= 2'd0;
                            host_w0 <= 32'd0; host_w1 <= 32'd0;
                            host_w2 <= 32'd0;
                            host_w0_valid_q <= 1'b0;
                            host_error_r <= 1'b0;
                        end
                        host_irq_en_r <= pwdata[1];
                        if (pwdata[2]) begin
                            host_phase <= 2'd0;
                            host_w0 <= 32'd0; host_w1 <= 32'd0;
                            host_w2 <= 32'd0;
                            host_w0_valid_q <= 1'b0;
                            host_error_r <= 1'b0;
                            host_idx_r <= 7'd0;
                            host_is_param_r <= 1'b0;
                            host_auto_inc <= 1'b0;
                            host_written_count <= 8'd0;
                            host_irq_en_r <= 1'b0;
                        end
                    end
                    // CR-P0-10: model base in the weight stage (latched at submit)
                    12'h090: wrow_base_r   <= pwdata[11:0];
                    12'h094: wparam_base_r <= pwdata[19:0];
                    // R-EX-10: node index of PERF_DATA
                    12'h098: perf_idx_r    <= pwdata[6:0];
                    default: ;
                endcase
            end

            // ---------------- external IRQ events (sticky, W1C via 0x00C)
            if (evt_dma_done)  irq_status_r[2] <= 1'b1;
            if (evt_dma_error) irq_status_r[3] <= 1'b1;
            if (evt_cam_frame) irq_status_r[4] <= 1'b1;
            if (evt_vid_shell) irq_status_r[5] <= 1'b1;
            if (evt_spool)     irq_status_r[7] <= 1'b1;

            // ---------------- per-node cycle store: valid bit (the data goes to perf_mem)
            if (perf_wr) perf_vld_r[perf_node[6:0]] <= 1'b1;

            // ---------------- datapath reset window after SOFT_RESET / reset:
            // job_start is held back until the datapath is out of reset
            if (soft_reset_q)           hold_cnt <= JOB_START_HOLD[7:0];
            else if (hold_cnt != 8'd0)  hold_cnt <= hold_cnt - 8'd1;

            // ---------------- job engine
            if (soft_reset_q) begin
                state         <= S_IDLE;
                dispatched    <= 1'b0;
                fetch_issued  <= 1'b0;
                desc_got      <= 1'b0;
                pfetch_issued <= 1'b0;
                score_done_r  <= 84'd0;
                score_busy_r  <= 84'd0;
                score_fault_r <= 84'd0;
                score_busy_any_r  <= 1'b0;
                score_fault_any_r <= 1'b0;
                cur_node_oh_r <= 84'd0;
                fault_info_r  <= 15'd0;
                irq_status_r[1] <= 1'b0;
                irq_status_r[6] <= 1'b0;
                wd_cnt        <= 32'd0;
                job_start_pend <= 1'b0;
            end else begin
                if (submit_busy) begin
                    // A submit while a job is running is an owner violation (the
                    // job id / owner_tag of the running job is kept).
                    fault_info_r <= {2'd1, cur_node_r[2:0], 2'd2, 8'h06};
                    irq_status_r[1] <= 1'b1;
                    score_busy_r <= 84'd0;
                    score_busy_any_r <= 1'b0;
                    state <= S_FAULT;
                end else if (fault_in) begin
                    // R-EX-09: a child fault stops the job in whatever state it is
                    // in (FETCH..COMMIT) and is attributed to CUR_NODE.
                    score_busy_r  <= 84'd0;
                    score_busy_any_r <= 1'b0;
                    if (OMIT_SCORE_BUSY_FAULT == 0)
                        score_fault_r <= score_fault_r | cur_node_oh_r;
                    score_fault_any_r <= 1'b1;
                    fault_info_r <= {2'd2, cur_node_r[2:0], 2'd0,
                                     (ext_fault_code == 8'd0) ? 8'h0B : ext_fault_code};
                    irq_status_r[1] <= 1'b1;
                    state <= S_FAULT;
                end else begin
                    case (state)
                        S_IDLE, S_DONE: begin
                            if (job_submit_q && ctrl_enable) begin
                                // CR-P0-07 / CR-P0-10: latch the job context.  The
                                // job id (owner_tag) changes only here, for an
                                // accepted submit.
                                job_id_r      <= submit_code_r;
                                job_start_r   <= job_desc_r[7:0];
                                job_model_r   <= job_desc_r[9:8];
                                job_frame_r   <= job_desc_r[31:16];
                                job_wrow_r    <= wrow_base_r;
                                job_wparam_r  <= wparam_base_r;
                                chain_cnt_r   <= 7'd0;
                                // No scoreboard-wide clear of `done`: see below.
                                score_busy_r  <= 84'd0;
                                score_fault_r <= 84'd0;
                                score_busy_any_r  <= 1'b0;
                                score_fault_any_r <= 1'b0;
                                fault_info_r  <= 15'd0;
                                irq_status_r[0] <= 1'b0;
                                irq_status_r[1] <= 1'b0;
                                cur_node_r    <= job_desc_r[7:0];
                                if (OMIT_SCORE_BUSY_FAULT == 0)
                                    cur_node_oh_r <= next_node_oh;
                                epoch_r       <= epoch_r + 7'd1;
                                job_cycles    <= 32'd0;
                                fetch_issued  <= 1'b0;
                                desc_got      <= 1'b0;
                                pfetch_issued <= 1'b0;
                                dispatched    <= 1'b0;
                                wd_cnt        <= 32'd0;
                                if (job_desc_r[7:0] >= prog_count_r) begin
                                    // START_NODE outside the program: FAULT 0x01, no
                                    // job_start (the datapath has nothing to fetch)
                                    fault_info_r    <= {2'd0, job_desc_r[2:0], 2'd2, 8'h01};
                                    irq_status_r[1] <= 1'b1;
                                    state           <= S_FAULT;
                                end else begin
                                    // Spec D.11: the done bit of a node is cleared in
                                    // the clock CUR_NODE moves to it (here and at
                                    // COMMIT of the previous node) and set again at
                                    // its COMMIT; every other bit keeps its value.
                                    score_done_r    <= score_done_r & ~next_node_oh;
                                    state           <= S_FETCH;
                                    // one-clock job_start; after SOFT_RESET / reset it
                                    // waits until the datapath reset window is over
                                    if (hold_cnt == 8'd0) job_start_q    <= 1'b1;
                                    else                  job_start_pend <= 1'b1;
                                end
                            end
                        end

                        S_FETCH: begin
                            job_cycles <= job_cycles + 32'd1;
                            if (fetch_now) fetch_issued <= 1'b1;
                            if (desc_valid) begin
                                desc_latched <= desc_data;
                                desc_got <= 1'b1;
                            end
                            // The CRC engine ignores a start while busy.  After a
                            // SOFT_RESET it may still be finishing the aborted job's
                            // computation: wait for it, so that its late `done` is
                            // not taken for this node's checksum.
                            if (fetch_go) begin
                                cur_desc_written_r  <= desc_written[cur_node_r[6:0]];
                                crc_start <= 1'b1;
                                state <= S_CRC;
                            end
                        end

                        S_CRC: begin
                            job_cycles <= job_cycles + 32'd1;
                            // parameter word of the node, read through param_idx
                            if (pfetch_now) begin
                                pfetch_issued <= 1'b1;
                                cur_param_written_r <= param_written[param_idx];
                            end
                            if (crc_done) begin
                                if (crc_value == d_checksum) begin
                                    state <= S_DECODE;
                                end else begin
                                    fault_info_r <= {2'd0, cur_node_r[2:0], 2'd2, 8'h03};
                                    irq_status_r[1] <= 1'b1;
                                    state <= S_FAULT;
                                end
                            end
                        end

                        S_DECODE: begin
                            job_cycles <= job_cycles + 32'd1;
                            decode_ok_r      <= !(desc_bad || shape_bad);
                            decode_dep_bad_r <= !dep_idx_ok;
                            decode_cause_r   <= desc_bad ? 8'h01 : 8'h02;
                            state            <= S_DECODE2;
                        end

                        S_DECODE2: begin
                            job_cycles <= job_cycles + 32'd1;
                            if (!decode_ok_r) begin
                                fault_info_r <= {2'd0, cur_node_r[2:0], 2'd2, decode_cause_r};
                                irq_status_r[1] <= 1'b1;
                                state <= S_FAULT;
                            end else if (decode_dep_bad_r) begin
                                fault_info_r <= {2'd1, cur_node_r[2:0], 2'd2, 8'h05};
                                irq_status_r[1] <= 1'b1;
                                state <= S_FAULT;
                            end else begin
                                state <= S_DEP;
                            end
                        end

                        S_DEP: begin
                            job_cycles <= job_cycles + 32'd1;
                            dep_ok_r <= dep_a_ok && dep_b_ok;
                            state    <= S_DEP2;
                        end

                        S_DEP2: begin
                            job_cycles <= job_cycles + 32'd1;
                            if (dep_ok_r) begin
                                state <= S_OWNER;
                            end else begin
                                // A dependency that is not `done` (not COMMITted by
                                // this job) can never become done: this FSM is the
                                // only writer of the scoreboard and it is waiting
                                // here.  Raise FAULT 0x05 now instead of looping
                                // (the old DEP<->DEP2 loop kept the watchdog from
                                // ever expiring because every cycle was a state change).
                                fault_info_r <= {2'd1, cur_node_r[2:0], 2'd2, 8'h05};
                                irq_status_r[1] <= 1'b1;
                                state <= S_FAULT;
                            end
                        end

                        S_OWNER: begin
                            job_cycles <= job_cycles + 32'd1;
                            if (owner_go) state <= S_DISPATCH;
                        end

                        S_DISPATCH: begin
                            job_cycles <= job_cycles + 32'd1;
                            if (!dispatched) begin
                                if (disp_valid && disp_ready) begin
                                    dispatched <= 1'b1;
                                    if (OMIT_SCORE_BUSY_FAULT == 0)
                                        score_busy_r <= score_busy_r | cur_node_oh_r;
                                    score_busy_any_r <= 1'b1;
                                end
                            end else if (node_done) begin
                                if (OMIT_SCORE_BUSY_FAULT == 0)
                                    score_busy_r <= score_busy_r & ~cur_node_oh_r;
                                score_busy_any_r <= 1'b0;
                                state <= S_COMMIT;
                            end
                        end

                        S_COMMIT: begin
                            job_cycles <= job_cycles + 32'd1;
                            if (commit_ready) begin
                                dispatched <= 1'b0;
                                fetch_issued <= 1'b0;
                                desc_got <= 1'b0;
                                pfetch_issued <= 1'b0;
                                wd_cnt <= 32'd0;
                                if (d_next == 8'hFF) begin
                                    score_done_r <= score_done_r | cur_node_oh_w;
                                    job_done_id <= job_id_r;
                                    job_done_cycles <= job_cycles;
                                    irq_status_r[0] <= 1'b1;
                                    state <= S_DONE;
                                end else if (chain_len >= prog_count_r) begin
                                    // A chain cannot visit more nodes than the
                                    // program has: next_node forms a loop.
                                    score_done_r <= score_done_r | cur_node_oh_w;
                                    fault_info_r <= {2'd0, cur_node_r[2:0], 2'd2, 8'h01};
                                    irq_status_r[1] <= 1'b1;
                                    state <= S_FAULT;
                                end else begin
                                    chain_cnt_r <= chain_cnt_r + 7'd1;
                                    cur_node_r <= d_next;
                                    if (OMIT_SCORE_BUSY_FAULT == 0)
                                        cur_node_oh_r <= next_node_oh;
                                    // d_next < PROG_COUNT <= 84 (checked in DECODE)
                                    score_done_r <= (score_done_r | cur_node_oh_w) & ~next_node_oh;
                                    state <= S_FETCH;
                                end
                            end
                        end

                        S_FAULT: begin
                            // stay until CTRL.SOFT_RESET
                        end

                        default: state <= S_FAULT;
                    endcase
                end

                // job_start of an accepted job that arrived inside the datapath
                // reset window: emitted when the window is over (not for a job
                // that has meanwhile faulted)
                if (job_start_pend && (hold_cnt == 8'd0) && (state != S_FAULT)) begin
                    job_start_q    <= 1'b1;
                    job_start_pend <= 1'b0;
                end else if (state == S_FAULT) begin
                    job_start_pend <= 1'b0;
                end
            end

            // ---------------- watchdog: WATCHDOG cycles without progress.
            // A coincident CTRL.SOFT_RESET wins (the reset must not be turned
            // back into FAULT by a watchdog that expires in the same cycle); so
            // does every FSM event of event_now.
            if (active && !event_now && !soft_reset_q) begin
                if (watchdog_expired_w) begin
                    fault_info_r <= {2'd2, cur_node_r[2:0], 2'd2, 8'h04};
                    irq_status_r[1] <= 1'b1;
                    irq_status_r[6] <= 1'b1;
                    score_busy_r <= 84'd0;
                    score_busy_any_r <= 1'b0;
                    state <= S_FAULT;
                end else begin
                    wd_cnt <= wd_cnt_inc_w;
                end
            end else begin
                wd_cnt <= 32'd0;
            end
        end
    end
endmodule
