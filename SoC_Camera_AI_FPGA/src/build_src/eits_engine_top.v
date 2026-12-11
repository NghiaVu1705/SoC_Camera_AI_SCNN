// eits_engine_top V0 - APB register file + CSR-fed self-test slice on the REAL compute array.
//
// What this is: the first integrated engine top of the EyeInTheSky SoC. It exposes the
// register window of Table 3.5 of the technical report (0x000..0x020, unchanged) plus the
// self-test extension documented in hardware/fpga/soc/ENGINE_CSR_V0.md, and drives the
// frozen eits_compute_array (12 PE x SIMD16 MAC array and 12 RNE requantiser lanes)
// through a small sequencer. The CPU loads bias / requant parameters / activation vectors /
// weight rows through the CSR windows, writes JOB_SUBMIT, and reads the results back.
//
// What this is NOT: the full graph executor. There is no DMA, descriptor reader, weight bank,
// source hub, output store or LIF path here (V0 scope; see docs/hardware/BringUp_V0.md for the
// integration gap list). The frozen RTL under hardware/fpga/rtl is instantiated unmodified.
//
// Memory style (V0.1, 07/11/2026): the SRC / WEIGHT / RESULT windows are block RAM (BSRAM), not flip-flop
// arrays. The first V0 build kept them in about 28 k flip-flops behind 900-sink write enables and
// 1000-fanout read multiplexers; Gowin P&R could not route it (PR0004: 656 unrouted nets at 50 MHz,
// 874 at 100 MHz). GowinSynthesis maps a small memory to flip-flops unless it is marked
// (* syn_ramstyle = "block_ram" *), so every window memory below carries that attribute.
//   SRC    4 banks x 32 words: bank w holds word w of every 128-bit vector; the feed address is
//          {pix_cnt, blk_cur[1:0]}; the BSRAM output registers are the first operand stage.
//   WEIGHT 48 banks x 4 words: bank j holds word j (PE*4 + w) of the block selected by blk_cur; the 48
//          output registers are the first stage of the 1536-bit weight operand.
//   RESULT 1 bank x 256 words, written one word per cycle by the sequencer (33 cycles per pixel), read by CSR.
// The SRC/WEIGHT read port belongs to the sequencer while a job runs: CSR reads of those two windows
// while BUSY are answered with PSLVERR. BIAS / RQ_M / RQ_SH (744 flops, 36 narrow enables) stay in flops.
//
// Timing structure for the 100 MHz target (V0.2 .. V0.8, 07/11/2026; all verified by sim/tb_engine_top.v and the
// regression in sim/run_sim.sh; the numbers of every step are in hardware/fpga/soc/TIMING_20261107.md):
//   OP_PIPE   a second register stage between the BSRAM outputs and the array (BSRAM -> DSP paths were -1.2 ns);
//             the activation vector goes through one copy (a_mid) before its 12 per-PE copies.
//   RQ copies free-running copies of the requantiser DSP operands (acc_op, rqm_op), see the comment at u_array.
//   CSR front end: the APB request is registered once and handled over four wait states (see "CSR front end");
//             the address / data copies that feed the 52 BSRAM address and data pins are replicated six times.
//   Sequencer: one-hot state, the array is never back-pressured (out_ready = 1), results are caught by free-running
//             pipeline registers, every handshake is observed through a registered flag (see "sequencer").
// Cycle counts: job N=8, K=4 takes 548 clk_neural cycles (203 with flip-flop windows): +32 per pixel for the
// serial RESULT store, and roughly +4 per block / +3 per pixel for the registered handshakes and operand stages.
//
// Clocking: everything runs in clk_neural (100 / 80 / 67 / 50 / 25 MHz chosen at build time).
// The APB slave port is driven by eits_apb_cdc from the AHB clock domain.
// Reset: rst_n is a synchronous-release, active-low reset for clk_neural.
module eits_engine_top #(
    parameter [15:0] CLK_MHZ = 16'd100,
    // 1: one extra register stage between the BSRAM output registers and the array operand ports (the
    //    activation register is duplicated per PE so each copy can sit next to its multipliers). It costs no
    //    cycle: the sequencer raises v_q one cycle after the BSRAM data is valid, which is exactly when the
    //    second stage becomes valid. 0 reproduces the first routed build (rtl_variants/eits_engine_top_v01_bram.v).
    parameter integer OP_PIPE = 1
) (
    input  wire        clk_neural,
    input  wire        rst_n,

    input  wire        psel,
    input  wire        penable,
    input  wire        pwrite,
    input  wire [11:0] paddr,
    input  wire [31:0] pwdata,
    output wire [31:0] prdata,
    output wire        pready,
    output wire        pslverr,

    output wire        irq,
    output wire        busy_o,
    output wire        done_o,
    output wire        fault_o
);
    // ------------------------------------------------------------------ constants
    localparam [31:0] ID_VALUE      = 32'h4549_5453;   // "EITS"
    localparam [31:0] VERSION_VALUE = 32'h0000_0001;
    // CAPS: [0] selftest slice=1, [1] dma_seq=0, [2] full_graph=0, [15:8] N_PE=12,
    //       [19:16] K_MAX=4, [27:24] PIX_MAX=8
    localparam [31:0] CAPS_VALUE    = 32'h0804_0C01;

    // one-hot sequencer state (st): a state test is one flip-flop, no 4-bit decode in front of any control net
    localparam integer I_IDLE = 0, I_CTX = 1, I_FEED = 2, I_WMAC = 3, I_RQIN = 4, I_WRQ = 5, I_STORE = 6,
                       I_DONE = 7, I_FAULT = 8;
    localparam [8:0] ST_IDLE  = 9'd1 << I_IDLE,  ST_CTX   = 9'd1 << I_CTX,   ST_FEED  = 9'd1 << I_FEED,
                     ST_WMAC  = 9'd1 << I_WMAC,  ST_RQIN  = 9'd1 << I_RQIN,  ST_WRQ   = 9'd1 << I_WRQ,
                     ST_STORE = 9'd1 << I_STORE, ST_DONE  = 9'd1 << I_DONE,  ST_FAULT = 9'd1 << I_FAULT;

    localparam [7:0] F_NONE = 8'h00, F_MAC = 8'h01, F_RQ = 8'h02, F_CFG = 8'h03,
                     F_TIMEOUT = 8'h04, F_BUSY = 8'h05;

    // ------------------------------------------------------------------ CSR front end (registered request)
    // The APB request is captured once into local registers (q_*); decode, window writes and the read multiplexers
    // then run from these registers over a fixed number of cycles with PREADY low, so no long route or wide mux sits
    // between the AHB-side CDC registers and the engine:
    //   S  setup phase  q_wr / q_addr / q_wdata <= APB request
    //   D  decode       one-hot selects registered (d_*, rs_*), PSLVERR decided; BSRAM read addresses follow q_addr
    //   E1 execute 1    write: commit pulse (registers / BSRAM written); read: first stage of the read multiplexers
    //   E2 execute 2    read: second stage (48:1 weight mux = three 16:1 muxes + a 3:1)
    //   E3 execute 3    read: final AND-OR -> rd_q
    //   R  respond      PREADY = 1, PRDATA = rd_q, PSLVERR = err_q
    // Every transfer (read or write) therefore has exactly four wait states; data returned equals the state at E1.
    localparam [2:0] C_IDLE = 3'd0, C_DEC = 3'd1, C_E1 = 3'd2, C_E2 = 3'd3, C_E3 = 3'd4, C_RESP = 3'd5;
    reg  [2:0]  cs;
    reg         q_wr;
    reg  [11:0] q_addr;
    reg  [31:0] q_wdata;
    wire setup  = psel & ~penable;

    // address decode (combinational on q_addr, stable from state D on)
    wire a_id    = (q_addr == 12'h000);
    wire a_ctrl  = (q_addr == 12'h004);
    wire a_stat  = (q_addr == 12'h008);
    wire a_irqs  = (q_addr == 12'h00C);
    wire a_jdesc = (q_addr == 12'h010);
    wire a_jsub  = (q_addr == 12'h014);
    wire a_jdone = (q_addr == 12'h018);
    wire a_finfo = (q_addr == 12'h01C);
    wire a_cyc   = (q_addr == 12'h020);
    wire a_ver   = (q_addr == 12'h024);
    wire a_caps  = (q_addr == 12'h028);
    wire a_clki  = (q_addr == 12'h02C);
    wire a_ccnt  = (q_addr == 12'h030);
    wire a_stcfg = (q_addr == 12'h040);
    wire a_stst  = (q_addr == 12'h044);

    wire sel_bias = (q_addr[11:8] == 4'h1) && (q_addr[7:6] == 2'b00) && (q_addr[5:2] < 4'd12) && !q_addr[1] && !q_addr[0];
    wire sel_rqm  = (q_addr[11:8] == 4'h1) && (q_addr[7:6] == 2'b01) && (q_addr[5:2] < 4'd12) && !q_addr[1] && !q_addr[0];
    wire sel_rqsh = (q_addr[11:8] == 4'h1) && (q_addr[7:6] == 2'b10) && (q_addr[5:2] < 4'd12) && !q_addr[1] && !q_addr[0];
    wire sel_src  = (q_addr[11:9] == 3'b001) && !q_addr[1] && !q_addr[0];                 // 0x200..0x3FF
    wire sel_wgt  = (q_addr[11:10] == 2'b01) && (q_addr[9:8] != 2'b11) && !q_addr[1] && !q_addr[0]; // 0x400..0x6FF
    wire sel_res  = (q_addr[11:10] == 2'b10) && !q_addr[1] && !q_addr[0];                 // 0x800..0xBFF

    wire sel_cfgwin = sel_bias | sel_rqm | sel_rqsh | sel_src | sel_wgt | a_stcfg;

    // weight window: block (0..3) and word inside the block (0..47 = PE*4 + w); only meaningful when sel_wgt.
    // The blocks are 0xC0 bytes apart, i.e. three 64-byte groups: q6 = q_addr[9:6] (0..11 inside the window) gives
    // block = q6 / 3 and PE-group = q6 % 3, so no subtractor or comparator sits in front of the BSRAM address pins.
    wire [3:0]  wq6   = q_addr[9:6];
    wire [1:0]  wblk  = (wq6 >= 4'd9) ? 2'd3 : (wq6 >= 4'd6) ? 2'd2 : (wq6 >= 4'd3) ? 2'd1 : 2'd0;
    wire [1:0]  wgrp  = (wq6 >= 4'd9) ? (wq6 - 4'd9) : (wq6 >= 4'd6) ? (wq6 - 4'd6) : (wq6 >= 4'd3) ? (wq6 - 4'd3) : wq6[1:0];
    wire [5:0]  wword = {wgrp, q_addr[5:2]};                      // 0..47

    // ------------------------------------------------------------------ state
    reg  [8:0]  st;
    wire s_idle = st[I_IDLE], s_ctx = st[I_CTX], s_feed = st[I_FEED], s_wmac = st[I_WMAC], s_rqin = st[I_RQIN],
         s_wrq = st[I_WRQ], s_store = st[I_STORE], s_done = st[I_DONE], s_fault = st[I_FAULT];
    reg         ctrl_enable, ctrl_irq_en;
    reg         soft_rst_req;
    reg  [3:0]  soft_rst_cnt;
    reg         arr_rst_n_q;
    reg  [31:0] job_desc_q, job_done_id_q, job_code_q, cycles_q;
    reg  [31:0] cyc_cnt, t0_q;
    reg         irq_done_q, irq_fault_q;
    reg  [7:0]  fault_code_q;
    reg  [2:0]  fault_slot_q;
    reg         fault_sticky_q;
    reg  [3:0]  stcfg_npix;      // N_PIX-1 field (valid 0..7)
    reg  [2:0]  stcfg_kblk;      // K_BLOCKS-1 field (valid 0..3)
    reg         stcfg_relu, stcfg_skiprq;
    reg         st_done_q, st_macerr_q, st_rqerr_q, st_cfgerr_q;
    reg  [7:0]  st_pixdone_q;
    reg  [5:0]  st_idx;          // word counter inside S_STORE (0..32)

    wire busy_w = ~(s_idle | s_fault | s_done);
    wire stat_free = !busy_w;

    // ------------------------------------------------------------------ windows
    reg [383:0]  bias_flat;       // 12 x S32
    reg [287:0]  rqm_flat;        // 12 x U24
    reg [71:0]   rqsh_flat;       // 12 x U6
    // SRC / WEIGHT / RESULT are block RAM: see the BSRAM section after the array hookup declarations

    // registered decode of a write (loaded at the end of state D) and the one-cycle commit pulse (state E1)
    reg        wr_commit_q;
    reg        d_ctrl, d_irqs, d_jdesc, d_jsub, d_stcfg;       // scalar register writes
    reg        d_bias, d_rqm, d_rqsh, d_src, d_wgt;            // window writes (already qualified with !busy)
    reg [3:0]  d_idx;                                          // BIAS / RQ_M / RQ_SH index
    reg [1:0]  d_sbank;                                        // SRC: word inside the vector
    reg [4:0]  d_saddr;                                        // SRC: vector
    reg [5:0]  d_wword;                                        // WEIGHT: word inside the block
    reg [1:0]  d_wblk;                                         // WEIGHT: block
    reg        d_wnz;                                          // write data is non-zero (JOB_SUBMIT)
    wire       cm_wr = wr_commit_q;

    genvar gi;
    generate
        for (gi = 0; gi < 12; gi = gi + 1) begin : g_bias
            localparam [3:0] IDX = gi;
            always @(posedge clk_neural)
                if (cm_wr && d_bias && (d_idx == IDX)) bias_flat[gi*32 +: 32] <= q_wdata;
        end
        for (gi = 0; gi < 12; gi = gi + 1) begin : g_rqm
            localparam [3:0] IDX = gi;
            always @(posedge clk_neural)
                if (cm_wr && d_rqm && (d_idx == IDX)) rqm_flat[gi*24 +: 24] <= q_wdata[23:0];
        end
        for (gi = 0; gi < 12; gi = gi + 1) begin : g_rqsh
            localparam [3:0] IDX = gi;
            always @(posedge clk_neural)
                if (cm_wr && d_rqsh && (d_idx == IDX)) rqsh_flat[gi*6 +: 6] <= q_wdata[5:0];
        end
    endgenerate

    // ------------------------------------------------------------------ array hookup
    reg          mac_ctx_valid_q;
    wire         mac_ctx_ready;
    reg          v_q;
    reg          first_q, last_q;
    reg  [31:0]  tag_q;
    wire         mac_in_ready;
    wire         mac_out_valid;
    wire [383:0] mac_out_acc;
    wire [11:0]  mac_out_error;
    wire [383:0] mac_out_lane_tag;
    wire [31:0]  mac_out_tag;
    wire         mac_busy, mac_coherence_fault;

    reg          rq_in_valid_q;
    wire         rq_in_ready;
    wire         rq_out_valid;
    wire [95:0]  rq_out_value;
    wire [11:0]  rq_out_error;
    wire [383:0] rq_out_scaled32;
    wire [11:0]  rq_out_scaled32_error;
    wire [383:0] rq_out_lane_tag;
    wire [31:0]  rq_out_tag;
    wire         rq_coherence_fault;

    reg  [383:0] acc_q;
    reg  [11:0]  macerr_q;
    reg  [95:0]  rq8_q;
    reg  [11:0]  rqerr_q;
    reg  [383:0] sc_q;
    reg  [11:0]  scerr_q;
    reg  [2:0]   pix_cnt;
    reg  [3:0]   blk_cur;     // block being presented for the current pixel (0..K; K = all presented)
    reg          data_ok;     // a_q/w_q have loaded the data of blk_cur
    reg  [15:0]  idle_cnt;

    wire [2:0] k_last  = stcfg_kblk;                 // K-1
    wire [3:0] k_total = {1'b0, stcfg_kblk} + 4'd1;  // K

    // ------------------------------------------------------------------ BSRAM windows (SRC, WEIGHT)
    // One shared read address per window. While a job runs (busy_w) the sequencer owns it; otherwise it
    // follows the registered CSR address q_addr, so a CSR read is served by the same BSRAM output registers
    // (valid in state E1 of the CSR front end). The BSRAM output registers a_q / w_q are the first operand
    // stage; OP_PIPE adds the second one in front of the array.
    // feed_sel_q = busy_w delayed by one cycle: the sequencer needs its address only from the second cycle of a
    // job on (the first BSRAM sample of the feed is taken at the end of the first S_FEED cycle, S_CTX lasts >= 1
    // cycle), and a CSR read never overlaps the cycle after a job. A registered select keeps the sequencer state
    // decode out of the 52 BSRAM address-pin cones.
    reg feed_sel_q;
    always @(posedge clk_neural) feed_sel_q <= busy_w;
    wire [4:0]    src_ra = feed_sel_q ? {pix_cnt, blk_cur[1:0]} : q_addr[8:4];
    // The 48 weight banks are addressed from six copies (one per group of 8 banks) of the block counter and of the
    // CSR address bits [9:6]: a single copy had to reach all 48 address pins across the die (-1.6 ns, 11 ns of routing).
    (* syn_preserve = 1 *) reg [1:0] blkd [0:5];     // copies of blk_cur[1:0]
    (* syn_preserve = 1 *) reg [3:0] qaw  [0:5];     // copies of q_addr[9:6]
    (* syn_preserve = 1 *) reg [31:0] qdw [0:5];     // copies of q_wdata for the BSRAM data inputs (52 banks)
    always @(posedge clk_neural)
        if (cs == C_IDLE && setup) begin
            qaw[0] <= paddr[9:6]; qaw[1] <= paddr[9:6]; qaw[2] <= paddr[9:6];
            qaw[3] <= paddr[9:6]; qaw[4] <= paddr[9:6]; qaw[5] <= paddr[9:6];
            qdw[0] <= pwdata; qdw[1] <= pwdata; qdw[2] <= pwdata;
            qdw[3] <= pwdata; qdw[4] <= pwdata; qdw[5] <= pwdata;
        end
    function [1:0] f_wblk(input [3:0] q6);
        f_wblk = (q6 >= 4'd9) ? 2'd3 : (q6 >= 4'd6) ? 2'd2 : (q6 >= 4'd3) ? 2'd1 : 2'd0;
    endfunction
    wire [127:0]  a_q;          // BSRAM output registers (also the CSR read data of SRC / WEIGHT)
    wire [1535:0] w_q;
    wire [1535:0] a_arr;        // operands of the array
    wire [1535:0] w_arr;

    generate
        // SRC: bank w = word w of the vector; vector v = pix*4 + blk; window word index = 4*v + w
        for (gi = 0; gi < 4; gi = gi + 1) begin : g_src
            localparam [1:0] BK = gi;
            (* syn_ramstyle = "block_ram" *) reg [31:0] mem [0:31];
            reg [31:0] q;
            integer k;
            initial for (k = 0; k < 32; k = k + 1) mem[k] = 32'd0;
            always @(posedge clk_neural) begin
                if (cm_wr && d_src && (d_sbank == BK)) mem[d_saddr] <= qdw[gi];
                q <= mem[src_ra];
            end
            assign a_q[gi*32 +: 32] = q;
        end
        // WEIGHT: bank j = word j (PE*4 + w) of the block; address = block
        for (gi = 0; gi < 48; gi = gi + 1) begin : g_wgt
            localparam [5:0] BJ = gi;
            (* syn_ramstyle = "block_ram" *) reg [31:0] mem [0:3];
            reg [31:0] q;
            integer k;
            initial for (k = 0; k < 4; k = k + 1) mem[k] = 32'd0;
            always @(posedge clk_neural) begin
                if (cm_wr && d_wgt && (d_wword == BJ)) mem[d_wblk] <= qdw[gi/8];
                q <= mem[feed_sel_q ? blkd[gi/8] : f_wblk(qaw[gi/8])];
            end
            assign w_q[gi*32 +: 32] = q;
        end
        if (OP_PIPE != 0) begin : g_op_pipe
            // a_op / w_op are NOT marked syn_preserve on purpose: GowinSynthesis then packs them into the input
            // registers (AREG/BREG, clock enable tied high) of the 192 MULT12X12, which removes the 3.7 ns of
            // multiplier input setup from the fabric path and about 2 750 flip-flops from the design.
            (* syn_preserve = 1 *) reg [127:0]  a_mid;   // one copy next to the SRC banks ...
            reg [1535:0] a_op;                           // ... then the per-PE copies of the activation vector
            reg [1535:0] w_op;
            always @(posedge clk_neural) begin
                a_mid <= a_q;
                a_op  <= {12{a_mid}};
                w_op  <= w_q;
            end
            assign a_arr = a_op;
            assign w_arr = w_op;
        end else begin : g_op_direct
            assign a_arr = {12{a_q}};
            assign w_arr = w_q;
        end
    endgenerate

    // Free-running copies of the requantiser DSP operands. GowinSynthesis packs a register that feeds a multiplier
    // input into the DSP's own input register together with that register's clock enable, so the CSR write
    // decode (rqm_flat) and the result capture enable (acc_q) ended up on the CE pins of the twelve MULT27X36 across
    // the die (-1.6 ns, 4.4 ns of routing). With these copies the DSP input registers have CE = 1.
    reg [287:0] rqm_op;
    reg [383:0] acc_op;
    always @(posedge clk_neural) begin
        rqm_op <= rqm_flat;
        acc_op <= acc_q;
    end

    eits_compute_array u_array (
        .clk(clk_neural), .rst_n(arr_rst_n_q),
        .mac_ctx_valid(mac_ctx_valid_q), .mac_ctx_ready(mac_ctx_ready),
        .mac_ctx_bias(bias_flat),
        .mac_in_valid(v_q), .mac_in_ready(mac_in_ready),
        .mac_in_activation(a_arr), .mac_in_weight(w_arr),
        .mac_in_first(first_q), .mac_in_last(last_q), .mac_in_tag(tag_q),
        .mac_out_valid(mac_out_valid), .mac_out_ready(1'b1),
        .mac_out_acc(mac_out_acc), .mac_out_error(mac_out_error),
        .mac_out_lane_tag(mac_out_lane_tag), .mac_out_tag(mac_out_tag),
        .mac_busy(mac_busy), .mac_coherence_fault(mac_coherence_fault),
        .rq_in_valid(rq_in_valid_q), .rq_in_ready(rq_in_ready),
        .rq_in_acc(acc_op), .rq_in_multiplier(rqm_op), .rq_in_shift(rqsh_flat),
        .rq_in_relu({12{stcfg_relu}}), .rq_in_tag(tag_q),
        .rq_out_valid(rq_out_valid), .rq_out_ready(1'b1),
        .rq_out_value(rq_out_value), .rq_out_error(rq_out_error),
        .rq_out_scaled32(rq_out_scaled32), .rq_out_scaled32_error(rq_out_scaled32_error),
        .rq_out_lane_tag(rq_out_lane_tag), .rq_out_tag(rq_out_tag),
        .rq_coherence_fault(rq_coherence_fault)
    );

    // ------------------------------------------------------------------ APB register writes
    wire submit_wr   = cm_wr & d_jsub;
    wire cfg_ok      = (stcfg_npix <= 4'd7) && (stcfg_kblk <= 3'd3);
    wire submit_go   = submit_wr && ctrl_enable && !busy_w && !s_fault && d_wnz && cfg_ok;
    wire submit_busy = submit_wr && busy_w;
    wire submit_bad  = submit_wr && !busy_w && (!ctrl_enable || !d_wnz || !cfg_ok);

    wire rst_pulse_start = cm_wr & d_ctrl & q_wdata[1];

    // reset of the datapath: registered, 8 cycles
    always @(posedge clk_neural) begin
        if (!rst_n) begin
            soft_rst_cnt <= 4'd0;
            arr_rst_n_q  <= 1'b0;
        end else begin
            if (rst_pulse_start) soft_rst_cnt <= 4'd8;
            else if (soft_rst_cnt != 4'd0) soft_rst_cnt <= soft_rst_cnt - 4'd1;
            arr_rst_n_q <= (soft_rst_cnt == 4'd0) && !rst_pulse_start;
        end
    end
    wire soft_rst_active = (soft_rst_cnt != 4'd0) || !arr_rst_n_q;

    // CSR scalar registers
    always @(posedge clk_neural) begin
        if (!rst_n) begin
            ctrl_enable <= 1'b0;
            ctrl_irq_en <= 1'b0;
            job_desc_q  <= 32'd0;
            stcfg_npix  <= 4'd7;
            stcfg_kblk  <= 3'd3;
            stcfg_relu  <= 1'b0;
            stcfg_skiprq<= 1'b0;
            cyc_cnt     <= 32'd0;
        end else begin
            cyc_cnt <= cyc_cnt + 32'd1;
            if (cm_wr && d_ctrl) begin
                ctrl_enable <= q_wdata[0];
                ctrl_irq_en <= q_wdata[2];
            end
            if (cm_wr && d_jdesc) job_desc_q <= {q_wdata[31:5], 5'd0};
            if (cm_wr && d_stcfg) begin
                stcfg_npix   <= q_wdata[3:0];
                stcfg_kblk   <= q_wdata[6:4];
                stcfg_relu   <= q_wdata[8];
                stcfg_skiprq <= q_wdata[9];
            end
        end
    end

    // ------------------------------------------------------------------ sequencer
    // One-hot FSM whose next-state logic sees only registers:
    //  * the array is never back-pressured (mac_out_ready = rq_out_ready = 1). Each result is caught in the cycle it
    //    is presented by free-running pipeline registers (*_pipe) with a registered valid (mvalid_q / rvalid_q); the
    //    capture registers load from the pipe one cycle later, with the registered valid as clock enable, and a
    //    sticky flag (have_mac_q / have_rq_q) tells the FSM that a result is there;
    //  * every other array handshake is observed through a registered flag (ctx_fire_q, fire_q, rqin_fire_q) and the
    //    two coherence faults through macf_q / rqf_q (one cycle of lag; the array itself blocks transactions at once);
    //  * the valid registers (mac_ctx_valid_q, v_q, rq_in_valid_q) clear in the cycle of their own handshake
    //    (valid & ready), so the elastic protocol stays exact: one flip-flop carries the array's ready cone.
    integer     kk;
    reg         ctx_fire_q, fire_q, rqin_fire_q;
    reg         mvalid_q, rvalid_q;
    reg         have_mac_q, have_rq_q;
    reg         macf_q, rqf_q;
    reg [1:0]   dwait;                  // S_FEED: cycles still to wait for the operand pipeline (see below)
    reg [383:0] acc_pipe, sc_pipe;
    reg [95:0]  rq8_pipe;
    reg [11:0]  macerr_pipe, rqerr_pipe, scerr_pipe;

    always @(posedge clk_neural) begin
        ctx_fire_q  <= mac_ctx_valid_q & mac_ctx_ready;
        fire_q      <= v_q & mac_in_ready;
        rqin_fire_q <= rq_in_valid_q & rq_in_ready;
        mvalid_q    <= mac_out_valid;
        rvalid_q    <= rq_out_valid;
        macf_q      <= mac_coherence_fault;
        rqf_q       <= rq_coherence_fault;
        acc_pipe    <= mac_out_acc;
        macerr_pipe <= mac_out_error;
        rq8_pipe    <= rq_out_value;
        rqerr_pipe  <= rq_out_error;
        sc_pipe     <= rq_out_scaled32;
        scerr_pipe  <= rq_out_scaled32_error;
    end

    always @(posedge clk_neural) begin
        if (mvalid_q) begin
            acc_q    <= acc_pipe;
            macerr_q <= macerr_pipe;
        end
        if (rvalid_q) begin
            rq8_q   <= rq8_pipe;
            rqerr_q <= rqerr_pipe;
            sc_q    <= sc_pipe;
            scerr_q <= scerr_pipe;
        end
    end

    wire progress = fire_q | ctx_fire_q | rqin_fire_q | mvalid_q | rvalid_q | s_store;

    // registered helper flags of the pixel store: first S_STORE cycle, any MAC error, any RQ / scaled32 error
    reg s_store_q, macerr_any_q, rqerr_any_q;
    always @(posedge clk_neural) begin
        s_store_q    <= s_store;
        macerr_any_q <= |macerr_q;
        rqerr_any_q  <= (|rqerr_q) | (|scerr_q);
    end
    wire st_first = s_store & ~s_store_q;
    wire last_pixel = ({1'b0, pix_cnt} == stcfg_npix[3:0]);

    reg progress_q;
    always @(posedge clk_neural) progress_q <= progress;

    always @(posedge clk_neural) begin
        if (!rst_n || soft_rst_active) begin
            st             <= ST_IDLE;
            mac_ctx_valid_q<= 1'b0;
            v_q            <= 1'b0;
            rq_in_valid_q  <= 1'b0;
            pix_cnt        <= 3'd0;
            blk_cur        <= 4'd0;
            for (kk = 0; kk < 6; kk = kk + 1) blkd[kk] <= 2'd0;
            data_ok        <= 1'b0;
            dwait          <= 2'd0;
            have_mac_q     <= 1'b0;
            have_rq_q      <= 1'b0;
            idle_cnt       <= 16'd0;
            irq_done_q     <= 1'b0;
            irq_fault_q    <= 1'b0;
            fault_code_q   <= F_NONE;
            fault_slot_q   <= 3'd0;
            fault_sticky_q <= 1'b0;
            st_done_q      <= 1'b0;
            st_macerr_q    <= 1'b0;
            st_rqerr_q     <= 1'b0;
            st_cfgerr_q    <= 1'b0;
            st_pixdone_q   <= 8'd0;
            st_idx         <= 6'd0;
            job_done_id_q  <= 32'd0;
            job_code_q     <= 32'd0;
            cycles_q       <= 32'd0;
            t0_q           <= 32'd0;
            first_q        <= 1'b0;
            last_q         <= 1'b0;
            tag_q          <= 32'd0;
        end else begin
            // valid registers clear in the cycle of their handshake; sets below override
            if (mac_ctx_valid_q && mac_ctx_ready) mac_ctx_valid_q <= 1'b0;
            if (v_q && mac_in_ready)              v_q <= 1'b0;
            if (rq_in_valid_q && rq_in_ready)     rq_in_valid_q <= 1'b0;
            if (mvalid_q) have_mac_q <= 1'b1;
            if (rvalid_q) have_rq_q  <= 1'b1;

            // W1C of IRQ_STATUS
            if (cm_wr && d_irqs) begin
                if (q_wdata[0]) begin irq_done_q <= 1'b0; st_done_q <= 1'b0; end
                if (q_wdata[1]) irq_fault_q <= 1'b0;
            end

            // submit-time faults (first fault wins)
            if ((submit_bad || submit_busy) && !fault_sticky_q) begin
                fault_sticky_q <= 1'b1;
                irq_fault_q    <= 1'b1;
                fault_code_q   <= submit_busy ? F_BUSY : F_CFG;
                fault_slot_q   <= 3'd5;
                st_cfgerr_q    <= 1'b1;
            end

            // idle watchdog while a job runs (progress is registered: a one-cycle lag is irrelevant for a
            // 4096-cycle timeout)
            if (busy_w) begin
                if (progress_q) idle_cnt <= 16'd0;
                else idle_cnt <= idle_cnt + 16'd1;
            end else idle_cnt <= 16'd0;

            // operand-load protocol of S_FEED. After a block fires (seen one cycle later as fire_q) blk_cur advances;
            // the BSRAM samples the new address at the end of the next cycle (a_q valid one cycle later, a_mid one more,
            // a_op one more), so v_q may be raised in the cycle in which data_ok is 1, which is 3 cycles after the advance:
            //   fire_q cycle: blk_cur++, data_ok <= 0, dwait <= 2;   then dwait counts 2, 1, 0 and data_ok <= 1 at dwait == 1.
            if (s_feed) begin
                if (fire_q) begin
                    blk_cur  <= blk_cur + 4'd1;
                    for (kk = 0; kk < 6; kk = kk + 1) blkd[kk] <= blk_cur[1:0] + 2'd1;
                    data_ok  <= 1'b0;
                    dwait    <= 2'd2;
                end else if (dwait != 2'd0) begin
                    dwait <= dwait - 2'd1;
                    if (dwait == 2'd1) data_ok <= 1'b1;
                end
            end

            case (1'b1)
                s_idle: begin
                    if (submit_go) begin
                        job_code_q   <= q_wdata;
                        t0_q         <= cyc_cnt;
                        pix_cnt      <= 3'd0;
                        blk_cur      <= 4'd0;
                        for (kk = 0; kk < 6; kk = kk + 1) blkd[kk] <= 2'd0;
                        data_ok      <= 1'b0;
                        dwait        <= 2'd2;
                        have_mac_q   <= 1'b0;
                        have_rq_q    <= 1'b0;
                        st_done_q    <= 1'b0;
                        st_macerr_q  <= 1'b0;
                        st_rqerr_q   <= 1'b0;
                        st_pixdone_q <= 8'd0;
                        irq_done_q   <= 1'b0;
                        mac_ctx_valid_q <= 1'b1;
                        st           <= ST_CTX;
                    end
                end
                s_ctx: begin
                    if (ctx_fire_q) st <= ST_FEED;
                end
                s_feed: begin
                    if (!v_q && !fire_q && data_ok && (blk_cur < k_total)) begin
                        first_q <= (blk_cur == 4'd0);
                        last_q  <= (blk_cur == {1'b0, k_last});
                        tag_q   <= {24'h5EED00, 5'd0, pix_cnt};
                        v_q     <= 1'b1;
                    end
                    if ((blk_cur == k_total) && !v_q && !fire_q) st <= ST_WMAC;
                end
                s_wmac: begin
                    if (have_mac_q) begin
                        have_mac_q <= 1'b0;
                        if (stcfg_skiprq) st <= ST_STORE;
                        else begin
                            // acc_q was loaded together with have_mac_q, acc_op follows it at the end of this cycle
                            rq_in_valid_q <= 1'b1;
                            st <= ST_RQIN;
                        end
                    end
                end
                s_rqin: begin
                    if (rqin_fire_q) st <= ST_WRQ;
                end
                s_wrq: begin
                    if (have_rq_q) begin
                        have_rq_q <= 1'b0;
                        st <= ST_STORE;
                    end
                end
                s_store: begin
                    // the 32 words of this pixel go into the RESULT RAM one per cycle (st_idx 0..31, pipeline
                    // register in front of the RAM); st_idx = 32 drains the last write, then the pixel is done
                    if (st_first) begin
                        if (macerr_any_q) st_macerr_q <= 1'b1;
                        if (!stcfg_skiprq && rqerr_any_q) st_rqerr_q <= 1'b1;
                    end
                    if (st_idx != 6'd32) st_idx <= st_idx + 6'd1;
                    else begin
                        st_idx <= 6'd0;
                        st_pixdone_q[pix_cnt] <= 1'b1;
                        if (last_pixel) st <= ST_DONE;
                        else begin
                            pix_cnt    <= pix_cnt + 3'd1;
                            blk_cur    <= 4'd0;
                            for (kk = 0; kk < 6; kk = kk + 1) blkd[kk] <= 2'd0;
                            data_ok    <= 1'b0;
                            dwait      <= 2'd2;
                            st         <= ST_FEED;
                        end
                    end
                end
                s_done: begin
                    cycles_q      <= cyc_cnt - t0_q + 32'd1;
                    job_done_id_q <= job_code_q;
                    st_done_q     <= 1'b1;
                    irq_done_q    <= 1'b1;
                    st            <= ST_IDLE;
                end
                s_fault: begin
                    // sticky until SOFT_RESET / reset
                end
                default: st <= ST_IDLE;
            endcase

            // fault detection (priority: coherence, then timeout)
            if (busy_w && !fault_sticky_q) begin
                if (macf_q) begin
                    fault_sticky_q <= 1'b1; irq_fault_q <= 1'b1; fault_code_q <= F_MAC; fault_slot_q <= 3'd0;
                    st <= ST_FAULT; v_q <= 1'b0; mac_ctx_valid_q <= 1'b0; rq_in_valid_q <= 1'b0;
                end else if (rqf_q) begin
                    fault_sticky_q <= 1'b1; irq_fault_q <= 1'b1; fault_code_q <= F_RQ; fault_slot_q <= 3'd1;
                    st <= ST_FAULT; v_q <= 1'b0; mac_ctx_valid_q <= 1'b0; rq_in_valid_q <= 1'b0;
                end else if (idle_cnt >= 16'd4095) begin
                    fault_sticky_q <= 1'b1; irq_fault_q <= 1'b1; fault_code_q <= F_TIMEOUT; fault_slot_q <= 3'd5;
                    st <= ST_FAULT; v_q <= 1'b0; mac_ctx_valid_q <= 1'b0; rq_in_valid_q <= 1'b0;
                end
            end
        end
    end

    // ------------------------------------------------------------------ RESULT RAM (256 x 32, pixel p at words 32p..32p+31)
    // Word layout of one pixel (identical to the CSR map in ENGINE_CSR_V0.md section 2):
    //   0..11 ACC[i] | 12..14 RQ8 packed (lane 4j at byte 0) | 15 reserved 0 | 16..27 SCALED32[i]
    //   28 FLAGS_A = {4'd0, rq_error[11:0], 4'd0, mac_error[11:0]} | 29 FLAGS_B = {20'd0, scaled32_error[11:0]} | 30..31 0
    // SKIP_RQ forces the RQ8 / SCALED32 / FLAGS_B / rq_error fields to 0. The memory has no reset: words of pixels
    // that no job has written yet read 0 (RAM initial value).
    reg [31:0] st_word;
    always @* begin
        case (st_idx[4:0])
            5'd0 : st_word = acc_q[  0 +: 32];
            5'd1 : st_word = acc_q[ 32 +: 32];
            5'd2 : st_word = acc_q[ 64 +: 32];
            5'd3 : st_word = acc_q[ 96 +: 32];
            5'd4 : st_word = acc_q[128 +: 32];
            5'd5 : st_word = acc_q[160 +: 32];
            5'd6 : st_word = acc_q[192 +: 32];
            5'd7 : st_word = acc_q[224 +: 32];
            5'd8 : st_word = acc_q[256 +: 32];
            5'd9 : st_word = acc_q[288 +: 32];
            5'd10: st_word = acc_q[320 +: 32];
            5'd11: st_word = acc_q[352 +: 32];
            5'd12: st_word = stcfg_skiprq ? 32'd0 : rq8_q[ 0 +: 32];
            5'd13: st_word = stcfg_skiprq ? 32'd0 : rq8_q[32 +: 32];
            5'd14: st_word = stcfg_skiprq ? 32'd0 : rq8_q[64 +: 32];
            5'd16: st_word = stcfg_skiprq ? 32'd0 : sc_q[  0 +: 32];
            5'd17: st_word = stcfg_skiprq ? 32'd0 : sc_q[ 32 +: 32];
            5'd18: st_word = stcfg_skiprq ? 32'd0 : sc_q[ 64 +: 32];
            5'd19: st_word = stcfg_skiprq ? 32'd0 : sc_q[ 96 +: 32];
            5'd20: st_word = stcfg_skiprq ? 32'd0 : sc_q[128 +: 32];
            5'd21: st_word = stcfg_skiprq ? 32'd0 : sc_q[160 +: 32];
            5'd22: st_word = stcfg_skiprq ? 32'd0 : sc_q[192 +: 32];
            5'd23: st_word = stcfg_skiprq ? 32'd0 : sc_q[224 +: 32];
            5'd24: st_word = stcfg_skiprq ? 32'd0 : sc_q[256 +: 32];
            5'd25: st_word = stcfg_skiprq ? 32'd0 : sc_q[288 +: 32];
            5'd26: st_word = stcfg_skiprq ? 32'd0 : sc_q[320 +: 32];
            5'd27: st_word = stcfg_skiprq ? 32'd0 : sc_q[352 +: 32];
            5'd28: st_word = {4'd0, (stcfg_skiprq ? 12'd0 : rqerr_q), 4'd0, macerr_q};
            5'd29: st_word = {20'd0, (stcfg_skiprq ? 12'd0 : scerr_q)};
            default: st_word = 32'd0;           // 15, 30, 31
        endcase
    end

    // registered write port: one word per cycle during S_STORE, st_idx 0..31 (32 = drain)
    reg        res_we_q;
    reg [7:0]  res_wa_q;
    reg [31:0] res_wd_q;
    always @(posedge clk_neural) begin
        res_we_q <= s_store && (st_idx[5] == 1'b0);
        res_wa_q <= {pix_cnt, st_idx[4:0]};
        res_wd_q <= st_word;
    end

    (* syn_ramstyle = "block_ram" *) reg [31:0] res_mem [0:255];
    reg [31:0] res_q;                       // RESULT word addressed by q_addr (CSR read data)
    integer res_k;
    initial for (res_k = 0; res_k < 256; res_k = res_k + 1) res_mem[res_k] = 32'd0;
    always @(posedge clk_neural) begin
        if (res_we_q) res_mem[res_wa_q] <= res_wd_q;
        res_q <= res_mem[q_addr[9:2]];
    end

    // ------------------------------------------------------------------ read mux (see the read-path comment below)
    wire [31:0] status_word = {24'd0, irq_done_q, ctrl_enable, fault_sticky_q,
                               stat_free, stat_free, stat_free,
                               (stat_free && !mac_busy), busy_w};
    // FAULT_INFO layout: [7:0] code, [9:8] origin(1), [12:10] slot, [14:13] type (0 parent)
    wire [31:0] finfo_w = {17'd0, 2'b00, fault_slot_q, 2'b01, fault_code_q};
    wire [31:0] stst_word = {16'd0, st_pixdone_q, 4'd0, st_cfgerr_q, st_rqerr_q, st_macerr_q, st_done_q};
    wire [31:0] stcfg_word = {22'd0, stcfg_skiprq, stcfg_relu, 1'b0, stcfg_kblk, stcfg_npix};

    // CSR front-end sequencer and read path (see the CSR front end comment above)
    reg [31:0] rd_q;
    reg        err_q;
    reg        pready_q;
    reg [13:0] rs_q;                 // one-hot scalar register select (see w1_sc)
    reg        rs_bias_q, rs_rqm_q, rs_rqsh_q, rs_src_q, rs_wgt_q, rs_res_q;
    (* syn_preserve = 1 *) reg [3:0]  ridx_q;   // BIAS / RQ_M / RQ_SH index (read side; kept apart from the write-side d_idx)
    (* syn_preserve = 1 *) reg [1:0]  rsrc_q;   // word inside the 128-bit SRC vector
    (* syn_preserve = 1 *) reg [5:0]  rwgt_q;   // word inside the WEIGHT block (0..47)

    always @(posedge clk_neural) begin
        if (!rst_n) cs <= C_IDLE;
        else case (cs)
            C_IDLE:  if (setup) cs <= C_DEC;
            C_DEC:   cs <= C_E1;
            C_E1:    cs <= C_E2;
            C_E2:    cs <= C_E3;
            C_E3:    cs <= C_RESP;
            default: cs <= C_IDLE;
        endcase
        pready_q    <= rst_n && (cs == C_E3);
        wr_commit_q <= rst_n && (cs == C_DEC) && q_wr;
    end

    // request capture: only in C_IDLE on a setup phase
    always @(posedge clk_neural)
        if (cs == C_IDLE && setup) begin
            q_wr    <= pwrite;
            q_addr  <= paddr;
            q_wdata <= pwdata;
        end

    wire rd_known = a_id | a_ctrl | a_stat | a_irqs | a_jdesc | a_jdone | a_finfo | a_cyc | a_ver | a_caps |
                    a_clki | a_ccnt | a_stcfg | a_stst | sel_bias | sel_rqm | sel_rqsh | sel_src | sel_wgt | sel_res;

    // registered decode (end of state D)
    always @(posedge clk_neural) begin
        if (cs == C_DEC) begin
            err_q     <= 1'b0;
            d_ctrl    <= 1'b0;  d_irqs  <= 1'b0;  d_jdesc <= 1'b0;  d_jsub  <= 1'b0;  d_stcfg <= 1'b0;
            d_bias    <= 1'b0;  d_rqm   <= 1'b0;  d_rqsh  <= 1'b0;  d_src   <= 1'b0;  d_wgt   <= 1'b0;
            rs_q      <= 14'd0;
            rs_bias_q <= 1'b0;  rs_rqm_q <= 1'b0; rs_rqsh_q <= 1'b0; rs_src_q <= 1'b0; rs_wgt_q <= 1'b0; rs_res_q <= 1'b0;
            d_idx     <= q_addr[5:2];
            d_sbank   <= q_addr[3:2];
            d_saddr   <= q_addr[8:4];
            d_wword   <= wword;
            d_wblk    <= wblk;
            d_wnz     <= |q_wdata;
            ridx_q    <= q_addr[5:2];
            rsrc_q    <= q_addr[3:2];
            rwgt_q    <= wword;
            if (q_wr) begin
                // legal writes: CTRL, IRQ_STATUS (W1C), JOB_DESC, JOB_SUBMIT, ST_CFG, windows (BIAS/RQ/SRC/WEIGHT)
                // while not busy; reject others
                if (!(a_ctrl | a_irqs | a_jdesc | a_jsub | (sel_cfgwin & !busy_w)))
                    err_q <= 1'b1;
                d_ctrl  <= a_ctrl;
                d_irqs  <= a_irqs;
                d_jdesc <= a_jdesc;
                d_jsub  <= a_jsub;
                d_stcfg <= a_stcfg & !busy_w;
                d_bias  <= sel_bias & !busy_w;
                d_rqm   <= sel_rqm  & !busy_w;
                d_rqsh  <= sel_rqsh & !busy_w;
                d_src   <= sel_src  & !busy_w;
                d_wgt   <= sel_wgt  & !busy_w;
            end else begin
                rs_q      <= {a_stst, a_stcfg, a_ccnt, a_clki, a_caps, a_ver, a_cyc, a_finfo,
                              a_jdone, a_jdesc, a_irqs, a_stat, a_ctrl, a_id};
                rs_bias_q <= sel_bias;
                rs_rqm_q  <= sel_rqm;
                rs_rqsh_q <= sel_rqsh;
                // the SRC/WEIGHT read port belongs to the sequencer while a job runs
                rs_src_q  <= sel_src & ~busy_w;
                rs_wgt_q  <= sel_wgt & ~busy_w;
                rs_res_q  <= sel_res;
                if ((sel_src | sel_wgt) & busy_w) err_q <= 1'b1;
                if (!rd_known) err_q <= 1'b1;
                // JOB_SUBMIT is write-only; reading it is an error (also covered by !rd_known)
                if (a_jsub) err_q <= 1'b1;
            end
        end
    end

    // first read stage (free-running registers; the select registers are stable from the end of state D and the BSRAM
    // output registers hold the addressed word from state E1 on): one registered word per source; the weight word is
    // selected in two steps (three 16:1 muxes, then 3:1) to keep every stage at about four logic levels
    reg [31:0] w1_sc, w1_bias, w1_rqm, w1_rqsh, w1_src, w1_wgt, w1g0, w1g1, w1g2;
    always @(posedge clk_neural) begin
        w1_sc   <= ({32{rs_q[0]}}  & ID_VALUE)
                 | ({32{rs_q[1]}}  & {29'd0, ctrl_irq_en, 1'b0, ctrl_enable})
                 | ({32{rs_q[2]}}  & status_word)
                 | ({32{rs_q[3]}}  & {30'd0, irq_fault_q, irq_done_q})
                 | ({32{rs_q[4]}}  & job_desc_q)
                 | ({32{rs_q[5]}}  & job_done_id_q)
                 | ({32{rs_q[6]}}  & finfo_w)
                 | ({32{rs_q[7]}}  & cycles_q)
                 | ({32{rs_q[8]}}  & VERSION_VALUE)
                 | ({32{rs_q[9]}}  & CAPS_VALUE)
                 | ({32{rs_q[10]}} & {16'd0, CLK_MHZ})
                 | ({32{rs_q[11]}} & cyc_cnt)
                 | ({32{rs_q[12]}} & stcfg_word)
                 | ({32{rs_q[13]}} & stst_word);
        w1_bias <= bias_flat[ridx_q*32 +: 32];
        w1_rqm  <= {8'd0, rqm_flat[ridx_q*24 +: 24]};
        w1_rqsh <= {26'd0, rqsh_flat[ridx_q*6 +: 6]};
        w1_src  <= a_q[rsrc_q*32 +: 32];
        w1g0    <= w_q[( 0 + rwgt_q[3:0])*32 +: 32];
        w1g1    <= w_q[(16 + rwgt_q[3:0])*32 +: 32];
        w1g2    <= w_q[(32 + rwgt_q[3:0])*32 +: 32];
        w1_wgt  <= (rwgt_q[5:4] == 2'd0) ? w1g0 : (rwgt_q[5:4] == 2'd1) ? w1g1 : w1g2;
    end

    // last read stage: select (end of state E3)
    always @(posedge clk_neural)
        if (cs == C_E3)
            rd_q <= w1_sc
                  | ({32{rs_bias_q}} & w1_bias)
                  | ({32{rs_rqm_q}}  & w1_rqm)
                  | ({32{rs_rqsh_q}} & w1_rqsh)
                  | ({32{rs_src_q}}  & w1_src)
                  | ({32{rs_wgt_q}}  & w1_wgt)
                  | ({32{rs_res_q}}  & res_q);

    assign prdata  = rd_q;
    assign pready  = pready_q;
    assign pslverr = err_q;

    assign irq     = ctrl_irq_en & (irq_done_q | irq_fault_q);
    assign busy_o  = busy_w;
    assign done_o  = irq_done_q;
    assign fault_o = fault_sticky_q;

endmodule
