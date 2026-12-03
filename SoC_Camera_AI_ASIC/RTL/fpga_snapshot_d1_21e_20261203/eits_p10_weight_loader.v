// eits_p10_weight_loader - Phase 12 weight loader (RTL Plan P12-03, Verification
// Plan VM-14, contract S3.1, DDR requester R1 of eits_p10_ddr_mux S2.2).
//
// Purpose: copy the rows192 slice of a node from the weight stage in DDR into the
// canonical weight bank (LOAD -> COMPUTE), fetch the params_g12 group records, and
// RELEASE the bank at the end of the node.  One job at a time; node_exec is the
// only master.  The loader owns no tile data: it forwards the DDR beats unchanged.
//
// ----------------------------------------------------------------------------
// JOB CHANNEL  (valid held with a stable payload until ready; the payload is
// captured in the handshake cycle; ready is high only in the idle state)
//   wl_req_op[1:0]    0 LOAD_ARM   1 RELEASE   2 PARAM_FETCH   (3 reserved: fault 0x0B)
//   wl_req_row0[11:0] LOAD_ARM: absolute first 192-B row in the weight stage
//                     (= WROW_BASE + weight_row_base, 0..2039)
//   wl_req_rows[9:0]  LOAD_ARM: G*K, 1..512 (anything else: fault 0x02, no command)
//   wl_req_owner/layer[31:0]  bank tags corr_a / corr_b (LOAD_ARM, RELEASE)
//   wl_req_paddr[31:0] PARAM_FETCH: byte address of the group record
//                     (= WSTAGE_BASE + WPARAM_BASE + 16*param_base + 144*g); must be a
//                     multiple of 16 (fault 0x02 otherwise); the record may start in
//                     the lower or upper 16 B of a 32-B beat (real data: both)
//   wl_done_valid/ready  one done per accepted request, held until popped.
//                     wl_done_error=1: the job failed (wl_fault is raised at the same
//                     time or earlier).  wl_pf_data is valid with wl_done_valid of a
//                     PARAM_FETCH (and stable until the next PARAM_FETCH).
//   wl_pf_data[743:0] = {shift[71:0], mult[287:0], bias[383:0]}; for lane i
//                     bias[32*i+:32] = record word i, mult[24*i+:24] = word 12+i [23:0],
//                     shift[6*i+:6] = word 24+i [5:0] (raw record values: lanes beyond
//                     the live lanes of the group are NOT zeroed here)
//   wl_fault / wl_fault_code[7:0]  sticky until reset; first fault wins
//   wl_progress       registered 1-cycle pulse per unit of real work (job accept,
//                     DDR request accepted, DDR beat accepted, bank command/reply/done
//                     handshake, bank beat accepted, done popped); no synthetic pulses
//
// ----------------------------------------------------------------------------
// LOAD_ARM  (bank must be FREE, wb_bank_state == 0; a non-FREE bank is an upstream
// protocol bug: fault 0x0B within 2 cycles of the request, NO bank command, NO DDR
// request)
//   CHK  : check rows / bank, address = WSTAGE_BASE + 192*row0, beats = 6*rows
//   CMD  : bank LOAD (op 0, rows, words = 48*rows, mode 01 BULK256 / 00 LEGACY32)
//          and, in parallel, the first DDR request (the bank pops the reply first;
//          early beats wait in the 2-entry skid FIFO)
//   RSP  : pop the reply (error != 0 or wrong op -> 0x09); from here until COMPUTE
//          wb_cmd_valid is held LOW (bulk_ready of the bank needs !cmd_valid)
//   STREAM: DDR reads in requests of 8 beats (the last one shorter), <= MAX_OUT (4)
//          requests outstanding; every returned beat goes through the skid FIFO to
//          the bank: bulk_data = beat, bulk_word_index = 8*beat_index, bulk_keep all
//          ones, bulk_last on the final beat, tags = job tags.  bulk_ready low is
//          waited out; no acceptance for BANK_TIMEOUT cycles while data waits: 0x09.
//          (BULK=0: the same beats are serialised into 8 legacy 32-bit words,
//          48 cycles per row.)
//   LDONE: pop load_done (error != 0 -> 0x09; load_done while still streaming -> 0x09)
//   CMD/RSP: bank COMPUTE (op 1), reply must be op 1 and error 0, then wl_done.
//   Cycle bound (ideal DDR, 1 beat/cycle): done <= 6*rows + 24 + L_first after the
//   request handshake; implemented (measured, all 70 layers): 6*rows + L_first + 6
//   (L_first = first request accepted -> first beat accepted; BULK=0: 48*rows + L_first + 6),
//   440 rows = 2,658 cycles at L_first = 12 (contract limit 2,700).
// RELEASE : bank RELEASE (op 2, the node tags), reply (error/op check), wl_done
//   (4 cycles after the request handshake, bound 8).  A RELEASE on a bank that
//   refuses it (state/owner/layer) comes back as a reply error: 0x09.
// PARAM_FETCH : one DDR request of 5 beats at (paddr & ~31); 144 bytes of the record
//   are extracted straight from the beats (no FIFO) into the 744 result flip-flops;
//   done <= 5 + L_first + 6 (implemented L_first + 7).
//
// FAULTS (cause map of the engine, S3; the first fault wins, the code is held until reset)
//   0x02 shape/limit   rows == 0 or > 512 (LOAD_ARM), PARAM paddr not a multiple of 16
//   0x07 DDR           rd_error with a beat (detected in the cycle the beat is presented), or no beat for
//                      DMA_TIMEOUT (1,024) cycles while beats are still expected or a request is pending (the
//                      timer runs from the last accepted beat or from the start of the job, also while the skid
//                      FIFO is full and also when the mux never accepts the request; BANK_TIMEOUT must stay
//                      below DMA_TIMEOUT)
//   0x09 weight load   bank command reply with error or wrong op, load_done with error (also load_done while
//                      the stream is still running), a bank handshake (command, reply, load_done) that does not
//                      complete within BANK_TIMEOUT (64) cycles, bulk beats refused for BANK_TIMEOUT cycles
//   0x0B internal      non-FREE bank at LOAD_ARM, rd_last at an unexpected position, a beat without an
//                      outstanding request, reserved op 3, illegal FSM state
//   After a fault the loader completes the running job with wl_done_error, issues no bank command and no DDR
//   request, drains and drops the DDR beats (rd_ready stays 1, the skid FIFO is flushed) and accepts no new
//   job until reset (dp reset).
//
// DDR REQUESTER PORT R1 (S2.2): rq_valid/ready, rq_addr (byte, 32-B aligned),
//   rq_beats (1..8 here); the return bus rd_data/rd_last/rd_error is shared, rd_valid
//   marks a beat of this requester, rd_ready is a REGISTERED output (= !skid-full).
//   A request may cross a 4 KiB boundary (the arbiter splits per beat).  Reset: idle,
//   no outstanding request is assumed (ddr_mux orphans them).
//
// BANK PORT: the canonical eits_weight_bank_core signal names with prefix wb_ (cmd_*,
//   cmd_rsp_*, bulk_*, load_done_*, bank_state; the legacy load_* pins are driven only
//   with BULK=0 and are constant 0 otherwise).  Tags: owner = wl_req_owner = corr_a,
//   layer = wl_req_layer = corr_b (wiring rule W2).
//
// Synthesis notes: only control state is reset (data registers, the skid FIFO data and
// the 744 result bits are not); no latches, no combinational path from an input to
// rd_ready/rq_valid/wb_cmd_valid/wl_req_ready (wl_req_ready depends on rst_n only);
// wb_bulk_valid = m_valid_q & (state == STREAM), both registered; 0 BSRAM.
// Area (Yosys synth_gowin -nowidelut -nobram -nolutram analogue, planning value only): BULK=1 744 LUT4 + 133 ALU,
// 1,490 FF; BULK=0 943 LUT4 + 136 ALU, 1,493 FF.
// Parameters: BULK (1 BULK256, 0 LEGACY32 serialiser), WSTAGE_BASE (32-B aligned base of
// the weight stage), DMA_TIMEOUT, BANK_TIMEOUT, MAX_OUT (outstanding requests, 1..7).
// Hierarchical names used by the testbench: state_q, fault_q, m_valid_q, s_valid_q,
// pop_cnt_q, out_cnt_q, pf_beat_q, rq_left_q, ret_left_q, rdy_q, cmd_v_q, rq_valid_q, bop_q.

`default_nettype none

module eits_p10_weight_loader #(
    parameter integer BULK         = 1,
    parameter [31:0]  WSTAGE_BASE  = 32'h1020_0000,
    parameter integer DMA_TIMEOUT  = 1024,
    parameter integer BANK_TIMEOUT = 64,
    parameter integer MAX_OUT      = 4
) (
    input  wire         clk,
    input  wire         rst_n,

    // ---- job channel (node_exec)
    input  wire         wl_req_valid,
    output wire         wl_req_ready,
    input  wire [1:0]   wl_req_op,
    input  wire [11:0]  wl_req_row0,
    input  wire [9:0]   wl_req_rows,
    input  wire [31:0]  wl_req_owner,
    input  wire [31:0]  wl_req_layer,
    input  wire [31:0]  wl_req_paddr,
    output wire         wl_done_valid,
    input  wire         wl_done_ready,
    output wire         wl_done_error,
    output wire [743:0] wl_pf_data,
    output wire         wl_fault,
    output wire [7:0]   wl_fault_code,
    output wire         wl_progress,

    // ---- weight bank (eits_weight_bank_core)
    output wire         wb_cmd_valid,
    input  wire         wb_cmd_ready,
    output wire [1:0]   wb_cmd_op,
    output wire [31:0]  wb_cmd_owner_tag,
    output wire [31:0]  wb_cmd_layer_tag,
    output wire [9:0]   wb_cmd_rows,
    output wire [15:0]  wb_cmd_words,
    output wire [1:0]   wb_cmd_load_mode,
    input  wire         wb_cmd_rsp_valid,
    output wire         wb_cmd_rsp_ready,
    input  wire [1:0]   wb_cmd_rsp_op,
    input  wire [3:0]   wb_cmd_rsp_error,
    output wire         wb_bulk_valid,
    input  wire         wb_bulk_ready,
    output wire [31:0]  wb_bulk_owner_tag,
    output wire [31:0]  wb_bulk_layer_tag,
    output wire [15:0]  wb_bulk_word_index,
    output wire [255:0] wb_bulk_data,
    output wire [31:0]  wb_bulk_keep,
    output wire         wb_bulk_last,
    output wire         wb_load_valid,
    input  wire         wb_load_ready,
    output wire [31:0]  wb_load_owner_tag,
    output wire [31:0]  wb_load_layer_tag,
    output wire [15:0]  wb_load_word_index,
    output wire [31:0]  wb_load_data,
    output wire         wb_load_last,
    input  wire         wb_load_done_valid,
    output wire         wb_load_done_ready,
    input  wire [3:0]   wb_load_done_error,
    input  wire [2:0]   wb_bank_state,

    // ---- DDR requester R1 (ddr_mux)
    output wire         rq_valid,
    input  wire         rq_ready,
    output wire [31:0]  rq_addr,
    output wire [7:0]   rq_beats,
    input  wire         rd_valid,
    output wire         rd_ready,
    input  wire [255:0] rd_data,
    input  wire         rd_last,
    input  wire         rd_error
);

    // ------------------------------------------------------------------ constants
    localparam [1:0] OP_LOAD_ARM = 2'd0;
    localparam [1:0] OP_RELEASE  = 2'd1;
    localparam [1:0] OP_PARAM    = 2'd2;
    localparam [1:0] B_LOAD      = 2'd0;
    localparam [1:0] B_COMPUTE   = 2'd1;
    localparam [1:0] B_RELEASE   = 2'd2;
    localparam [7:0] FC_LIMIT    = 8'h02;
    localparam [7:0] FC_DMA      = 8'h07;
    localparam [7:0] FC_WLOAD    = 8'h09;
    localparam [7:0] FC_INTERNAL = 8'h0B;

    localparam [3:0] S_IDLE   = 4'd0;
    localparam [3:0] S_CHK    = 4'd1;
    localparam [3:0] S_CMD    = 4'd2;
    localparam [3:0] S_RSP    = 4'd3;
    localparam [3:0] S_STREAM = 4'd4;
    localparam [3:0] S_LDONE  = 4'd5;
    localparam [3:0] S_PARAM  = 4'd6;
    localparam [3:0] S_DONE   = 4'd7;
    localparam [3:0] S_HALT   = 4'd8;

    function integer clog2;
        input integer value;
        integer v;
        begin
            clog2 = 0;
            v = value - 1;
            while (v > 0) begin
                clog2 = clog2 + 1;
                v = v >> 1;
            end
        end
    endfunction

    localparam integer DTW = clog2(DMA_TIMEOUT) + 1;
    localparam integer BTW = clog2(BANK_TIMEOUT) + 1;
    /* verilator lint_off WIDTHTRUNC */
    localparam [DTW-1:0] DTO_LAST   = DMA_TIMEOUT - 1;
    localparam [DTW-1:0] DTO_LAST_M = (DMA_TIMEOUT > 1) ? (DMA_TIMEOUT - 2) : 0;
    localparam [BTW-1:0] BTO_LAST   = BANK_TIMEOUT - 1;
    localparam [BTW-1:0] BTO_LAST_M = (BANK_TIMEOUT > 1) ? (BANK_TIMEOUT - 2) : 0;
    localparam [2:0]     MAXOUT3    = MAX_OUT;
    /* verilator lint_on WIDTHTRUNC */

    // ------------------------------------------------------------------ state
    reg  [3:0]   state_q;
    reg          fault_q;
    reg  [7:0]   fcode_q;
    reg          done_err_q;
    reg          cmd_v_q;
    reg          rq_valid_q;
    reg  [11:0]  rq_left_q;      // beats still to be requested (incl. the pending request)
    reg  [2:0]   out_cnt_q;      // requests accepted by the mux whose last beat has not returned
    reg  [11:0]  ret_left_q;     // beats still to be received from the DDR
    // Pre-registered zero/one flags eliminate the 12-bit ret_left_q compare & fanout loop into fault_n/data.
    (* syn_preserve = 1 *) reg ret_nz_dat_q;
    (* syn_preserve = 1 *) reg ret_nz_cnt_q;
    (* syn_preserve = 1 *) reg ret_nz_flt_q;
    reg          ret_one_q;
    reg          dto_last_q;
    reg          bto_last_q;
    reg  [2:0]   ret_phase_q;    // beat position inside the current request
    reg          rdy_q;          // rd_ready (registered) == !s_valid_q
    reg          m_valid_q;
    reg          s_valid_q;
    (* syn_preserve = 1 *) reg s_valid_hi_q;
    reg  [2:0]   pf_beat_q;
    reg  [DTW-1:0] dto_q;
    reg  [BTW-1:0] bto_q;
    reg          progress_q;

    // job / datapath registers without reset (written before use)
    reg  [1:0]   op_q;
    reg  [1:0]   bop_q;
    reg  [31:0]  owner_q;
    reg  [31:0]  layer_q;
    reg  [11:0]  row0_q;
    reg  [9:0]   rows_q;
    reg  [15:0]  words_q;
    reg  [26:0]  addr_q;         // request address bits [31:5]
    reg  [3:0]   palign_q;       // paddr[3:0]
    reg          pf_s_q;         // paddr[4]: record starts in the upper half of its first beat
    reg  [3:0]   rq_beats_q;
    reg  [255:0] m_data;
    reg  [255:0] s_data;
    reg  [11:0]  pop_left_q;
    reg  [11:0]  pop_cnt_q;
    reg          pop_last_q;

    // ------------------------------------------------------------------ decode
    wire st_idle   = (state_q == S_IDLE);
    wire st_chk    = (state_q == S_CHK);
    wire st_cmd    = (state_q == S_CMD);
    wire st_rsp    = (state_q == S_RSP);
    wire st_stream = (state_q == S_STREAM);
    wire st_ldone  = (state_q == S_LDONE);
    wire st_param  = (state_q == S_PARAM);
    wire st_done   = (state_q == S_DONE);
    wire job_busy  = st_chk | st_cmd | st_rsp | st_stream | st_ldone | st_param;

    wire job_acc   = wl_req_valid & wl_req_ready;

    // CHK-state arithmetic (rows <= 512 when it is used)
    /* verilator lint_off UNUSEDSIGNAL */
    wire [12:0] rows6   = {1'b0, rows_q, 2'b00} + {2'b00, rows_q, 1'b0};
    wire [19:0] row_off = {1'b0, row0_q, 7'd0} + {2'b00, row0_q, 6'd0};
    /* verilator lint_on UNUSEDSIGNAL */
    wire [15:0] rows48  = {1'b0, rows_q, 5'b00000} + {2'b00, rows_q, 4'b0000};
    wire [26:0] ld_addr = WSTAGE_BASE[31:5] + {12'd0, row_off[19:5]};
    wire [11:0] tot_ld  = rows6[11:0];
    wire [3:0]  first_beats = (|tot_ld[11:3]) ? 4'd8 : tot_ld[3:0];
    wire rows_bad  = (rows_q == 10'd0) | (rows_q[9] & (|rows_q[8:0]));
    wire bank_free = (wb_bank_state == 3'd0);
    wire chk_ld    = st_chk & (op_q == OP_LOAD_ARM);
    wire chk_rel   = st_chk & (op_q == OP_RELEASE);
    wire chk_pf    = st_chk & (op_q == OP_PARAM);
    wire chk_ld_ok = chk_ld & ~rows_bad & bank_free;
    wire chk_pf_ok = chk_pf & (palign_q == 4'd0);

    // ------------------------------------------------------------------ DDR return side
    wire acc      = rd_valid & rdy_q;
    wire exp_any  = ret_nz_cnt_q;
    wire exp_last = (ret_phase_q == 3'd7) | ret_one_q;
    wire acc_exp  = acc & exp_any;
    wire acc_exp_dat = acc & ret_nz_dat_q;
    wire acc_exp_flt = acc & ret_nz_flt_q;
    wire beat_end = acc_exp & exp_last;
    wire push     = acc_exp_dat & (op_q == OP_LOAD_ARM) & ~rd_error & ~fault_q;
    wire pf_acc   = acc_exp_dat & (op_q == OP_PARAM) & ~rd_error & ~fault_q & st_param;

    // ------------------------------------------------------------------ DDR request side
    wire rq_hs    = rq_valid_q & rq_ready;
    wire gen_can  = (rq_left_q != 12'd0) & ~rq_valid_q & (out_cnt_q < MAXOUT3) & ~fault_q;
    wire [3:0] gen_beats = (|rq_left_q[11:3]) ? 4'd8 : rq_left_q[3:0];

    // ------------------------------------------------------------------ bank stream side
    wire pop_en;                 // the FIFO head leaves the FIFO this cycle
    wire beat_pop;               // one beat is fully handed to the bank this cycle
    wire stream_last;            // ... and it is the final beat
    wire stream_wait;            // FIFO data waits and the bank does not accept

    // ------------------------------------------------------------------ timers
    wire bw_wait = (st_cmd & ~wb_cmd_ready) | (st_rsp & ~wb_cmd_rsp_valid) |
                   (st_ldone & ~wb_load_done_valid) | stream_wait;
    // DDR watchdog: cycles since the last accepted beat while beats are still expected or a request is pending
    // (so a request the mux never accepts is caught as well)
    wire dto_run = (ret_nz_flt_q | rq_valid_q) & ~acc & ~fault_q;

    // ------------------------------------------------------------------ fault events
    wire ev_rows    = chk_ld & rows_bad;
    wire ev_nonfree = chk_ld & ~rows_bad & ~bank_free;
    wire ev_align   = chk_pf & (palign_q != 4'd0);
    wire ev_badop   = st_chk & (op_q == 2'd3);
    wire ev_rderr   = rd_valid & rd_error;
    wire ev_dmato   = dto_run & dto_last_q;
    wire ev_stray   = acc & ~ret_nz_flt_q;
    wire ev_lastpos = acc_exp_flt & (rd_last ^ exp_last);
    wire ev_rsp     = st_rsp & wb_cmd_rsp_valid &
                      ((wb_cmd_rsp_error != 4'd0) | (wb_cmd_rsp_op != bop_q));
    wire ev_ldone   = (st_ldone & wb_load_done_valid & (wb_load_done_error != 4'd0)) |
                      (st_stream & wb_load_done_valid);
    wire ev_bto     = bw_wait & bto_last_q;
    wire ev_illegal = (state_q > S_HALT);
    wire f_dma      = ev_rderr | ev_dmato;
    wire f_limit    = ev_rows | ev_align;
    wire f_wload    = ev_rsp | ev_ldone | ev_bto;
    wire f_internal = ev_nonfree | ev_badop | ev_stray | ev_lastpos | ev_illegal;
    wire fault_ev   = f_dma | f_limit | f_wload | f_internal;
    wire fault_n    = fault_ev & ~fault_q;
    wire [7:0] fcode_n = f_dma ? FC_DMA : (f_limit ? FC_LIMIT : (f_wload ? FC_WLOAD : FC_INTERNAL));

    // ------------------------------------------------------------------ next state
    reg [3:0] state_n;
    always @* begin
        state_n = state_q;
        case (state_q)
            S_IDLE:   if (job_acc) state_n = S_CHK;
            S_CHK: begin
                if (chk_ld_ok | chk_rel) state_n = S_CMD;
                else if (chk_pf_ok)      state_n = S_PARAM;
            end
            S_CMD:    if (cmd_v_q & wb_cmd_ready) state_n = S_RSP;
            S_RSP:    if (wb_cmd_rsp_valid) state_n = (bop_q == B_LOAD) ? S_STREAM : S_DONE;
            S_STREAM: if (stream_last) state_n = S_LDONE;
            S_LDONE:  if (wb_load_done_valid) state_n = S_CMD;
            S_PARAM:  if (pf_acc & ret_one_q) state_n = S_DONE;
            S_DONE:   if (wl_done_ready) state_n = (fault_q | fault_n) ? S_HALT : S_IDLE;
            default:  state_n = S_HALT;
        endcase
        if (fault_n) begin
            if (job_busy)       state_n = S_DONE;
            else if (st_idle)   state_n = S_HALT;
        end
    end

    // ------------------------------------------------------------------ skid FIFO control
    wire m_ld_in = push & ~s_valid_q & (~m_valid_q | pop_en);
    wire m_ld_s  = s_valid_q & pop_en;
    (* syn_keep = 1 *) wire s_ld_in_lo = push & m_valid_q & ~pop_en & ~s_valid_q;
    (* syn_keep = 1 *) wire s_ld_in_hi = acc_exp_dat & (op_q == OP_LOAD_ARM) & ~rd_error & ~fault_q & m_valid_q & ~pop_en & ~s_valid_hi_q;
    wire m_valid_n = fault_n ? 1'b0 : (push | (m_valid_q & ~(pop_en & ~s_valid_q)));
    wire s_valid_n = fault_n ? 1'b0 : (s_valid_q ? ~pop_en : (push & m_valid_q & ~pop_en));

    // ------------------------------------------------------------------ control registers
    wire prog_ev = job_acc | rq_hs | acc | (cmd_v_q & wb_cmd_ready) | (st_rsp & wb_cmd_rsp_valid) |
                   (st_ldone & wb_load_done_valid) | (st_done & wl_done_ready) | beat_pop;

    always @(posedge clk) begin
        if (!rst_n) begin
            state_q      <= S_IDLE;
            fault_q      <= 1'b0;
            fcode_q      <= 8'h00;
            done_err_q   <= 1'b0;
            cmd_v_q      <= 1'b0;
            rq_valid_q   <= 1'b0;
            rq_left_q    <= 12'd0;
            out_cnt_q    <= 3'd0;
            ret_left_q   <= 12'd0;
            ret_nz_dat_q <= 1'b0;
            ret_nz_cnt_q <= 1'b0;
            ret_nz_flt_q <= 1'b0;
            ret_one_q    <= 1'b0;
            dto_last_q   <= (DMA_TIMEOUT == 1);
            bto_last_q   <= (BANK_TIMEOUT == 1);
            ret_phase_q  <= 3'd0;
            rdy_q        <= 1'b1;
            m_valid_q    <= 1'b0;
            s_valid_q    <= 1'b0;
            s_valid_hi_q <= 1'b0;
            pf_beat_q    <= 3'd0;
            dto_q        <= {DTW{1'b0}};
            bto_q        <= {BTW{1'b0}};
            progress_q   <= 1'b0;
        end else begin
            state_q    <= state_n;
            progress_q <= prog_ev & ~fault_q;
            dto_q      <= dto_run ? dto_q + 1'b1 : {DTW{1'b0}};
            dto_last_q <= dto_run ? (dto_q == DTO_LAST_M) : (DMA_TIMEOUT == 1);
            bto_q      <= bw_wait ? bto_q + 1'b1 : {BTW{1'b0}};
            bto_last_q <= bw_wait ? (bto_q == BTO_LAST_M) : (BANK_TIMEOUT == 1);

            if (fault_n) begin
                fault_q <= 1'b1;
                fcode_q <= fcode_n;
            end
            if (fault_n & job_busy) done_err_q <= 1'b1;
            else if (st_done & wl_done_ready) done_err_q <= 1'b0;

            // bank command valid
            if (fault_n)                                          cmd_v_q <= 1'b0;
            else if (chk_ld_ok | chk_rel | (st_ldone & wb_load_done_valid)) cmd_v_q <= 1'b1;
            else if (cmd_v_q & wb_cmd_ready)                      cmd_v_q <= 1'b0;

            // DDR request generator (first request is armed in CHK)
            if (fault_n) begin
                rq_valid_q <= 1'b0;
                rq_left_q  <= 12'd0;
            end else if (chk_ld_ok) begin
                rq_valid_q <= 1'b1;
                rq_left_q  <= tot_ld;
            end else if (chk_pf_ok) begin
                rq_valid_q <= 1'b1;
                rq_left_q  <= 12'd5;
            end else if (rq_hs) begin
                rq_valid_q <= 1'b0;
                rq_left_q  <= rq_left_q - {8'd0, rq_beats_q};
            end else if (gen_can) begin
                rq_valid_q <= 1'b1;
            end
            out_cnt_q <= out_cnt_q + {2'd0, rq_hs} - {2'd0, beat_end & (out_cnt_q != 3'd0)};

            // return side counters
            if (fault_n) begin
                ret_left_q   <= 12'd0;
                ret_nz_dat_q <= 1'b0;
                ret_nz_cnt_q <= 1'b0;
                ret_nz_flt_q <= 1'b0;
                ret_one_q    <= 1'b0;
                ret_phase_q  <= 3'd0;
            end else if (chk_ld_ok) begin
                ret_left_q   <= tot_ld;
                ret_nz_dat_q <= 1'b1;
                ret_nz_cnt_q <= 1'b1;
                ret_nz_flt_q <= 1'b1;
                ret_one_q    <= 1'b0;
                ret_phase_q  <= 3'd0;
            end else if (chk_pf_ok) begin
                ret_left_q   <= 12'd5;
                ret_nz_dat_q <= 1'b1;
                ret_nz_cnt_q <= 1'b1;
                ret_nz_flt_q <= 1'b1;
                ret_one_q    <= 1'b0;
                ret_phase_q  <= 3'd0;
            end else if (acc_exp) begin
                ret_left_q   <= ret_left_q - 12'd1;
                ret_nz_dat_q <= ~ret_one_q;
                ret_nz_cnt_q <= ~ret_one_q;
                ret_nz_flt_q <= ~ret_one_q;
                ret_one_q    <= (ret_left_q == 12'd2);
                ret_phase_q  <= exp_last ? 3'd0 : ret_phase_q + 3'd1;
            end

            // PARAM beat index
            if (chk_pf_ok)    pf_beat_q <= 3'd0;
            else if (pf_acc)  pf_beat_q <= pf_beat_q + 3'd1;

            // skid FIFO flags and registered rd_ready
            m_valid_q <= m_valid_n;
            s_valid_q <= s_valid_n;
            s_valid_hi_q <= s_valid_n;
            rdy_q     <= ~s_valid_n;
        end
    end

    // ------------------------------------------------------------------ data registers (no reset)
    always @(posedge clk) begin
        if (job_acc) begin
            op_q     <= wl_req_op;
            owner_q  <= wl_req_owner;
            layer_q  <= wl_req_layer;
            row0_q   <= wl_req_row0;
            rows_q   <= wl_req_rows;
            addr_q   <= wl_req_paddr[31:5];
            palign_q <= wl_req_paddr[3:0];
            pf_s_q   <= wl_req_paddr[4];
        end
        if (chk_ld_ok) begin
            addr_q     <= ld_addr;
            words_q    <= rows48;
            rq_beats_q <= first_beats;
            pop_left_q <= tot_ld;
            pop_last_q <= (tot_ld == 12'd1);
            pop_cnt_q  <= 12'd0;
            bop_q      <= B_LOAD;
        end
        if (chk_pf_ok) begin
            rq_beats_q <= 4'd5;
        end
        if (chk_rel) begin
            bop_q      <= B_RELEASE;
        end
        if (st_ldone & wb_load_done_valid) begin
            bop_q      <= B_COMPUTE;
        end
        if (rq_hs) begin
            addr_q     <= addr_q + 27'd8;
        end
        if (gen_can) begin
            rq_beats_q <= gen_beats;
        end
        if (beat_pop) begin
            pop_left_q <= pop_left_q - 12'd1;
            pop_last_q <= (pop_left_q == 12'd2);
            pop_cnt_q  <= pop_cnt_q + 12'd1;
        end
    end

    // skid FIFO data
    wire m_ld_in_hi = push & ~s_valid_hi_q & (~m_valid_q | pop_en);
    wire m_ld_s_hi  = s_valid_hi_q & pop_en;
    (* syn_keep = 1 *) wire m_ld_lo = m_ld_in | m_ld_s;
    (* syn_keep = 1 *) wire m_ld_hi = m_ld_in_hi | m_ld_s_hi;
    wire [255:0] m_data_nxt = s_valid_q ? s_data : rd_data;
    always @(posedge clk) begin
        if (m_ld_lo)          m_data[127:0]   <= m_data_nxt[127:0];
        if (m_ld_hi)          m_data[255:128] <= m_data_nxt[255:128];
        if (s_ld_in_lo)       s_data[127:0]   <= rd_data[127:0];
        if (s_ld_in_hi)       s_data[255:128] <= rd_data[255:128];
    end

    // ------------------------------------------------------------------ PARAM extraction
    // Record = 9 blocks of 16 B (bias 0-2, mult 3-5, shift 6-8).  Block r is stream block
    // r + s (s = paddr[4]) = beat (r+s)/2, half (r+s)%2: even r takes x_e, odd r takes x_o.
    wire [127:0] x_e = pf_s_q ? rd_data[255:128] : rd_data[127:0];
    wire [127:0] x_o = pf_s_q ? rd_data[127:0]   : rd_data[255:128];
    wire [383:0] pf_bias_w;
    wire [287:0] pf_mult_w;
    wire [71:0]  pf_shift_w;
    genvar r, w;
    generate
        for (r = 0; r < 9; r = r + 1) begin : g_blk
            /* verilator lint_off WIDTHTRUNC */
            localparam [2:0]  RB   = r / 2;
            /* verilator lint_on WIDTHTRUNC */
            localparam        ODD  = ((r % 2) == 1);
            wire [2:0]   bsel = ODD ? (RB + {2'b00, pf_s_q}) : RB;
            wire         en   = pf_acc & (pf_beat_q == bsel);
            /* verilator lint_off UNUSEDSIGNAL */
            wire [127:0] x    = ODD ? x_o : x_e;
            /* verilator lint_on UNUSEDSIGNAL */
            if (r < 3) begin : g_bias
                reg [127:0] blk;
                always @(posedge clk) if (en) blk <= x;
                assign pf_bias_w[128*r +: 128] = blk;
            end else if (r < 6) begin : g_mult
                for (w = 0; w < 4; w = w + 1) begin : g_w
                    reg [23:0] blk;
                    always @(posedge clk) if (en) blk <= x[32*w +: 24];
                    assign pf_mult_w[24*(4*(r-3)+w) +: 24] = blk;
                end
            end else begin : g_shift
                for (w = 0; w < 4; w = w + 1) begin : g_w
                    reg [5:0] blk;
                    always @(posedge clk) if (en) blk <= x[32*w +: 6];
                    assign pf_shift_w[6*(4*(r-6)+w) +: 6] = blk;
                end
            end
        end
    endgenerate

    // ------------------------------------------------------------------ bank-side stream (BULK256 / LEGACY32)
    generate
        if (BULK != 0) begin : g_bulk
            wire bk_v = m_valid_q & st_stream;
            assign wb_bulk_valid      = bk_v;
            assign wb_bulk_owner_tag  = owner_q;
            assign wb_bulk_layer_tag  = layer_q;
            assign wb_bulk_word_index = {1'b0, pop_cnt_q, 3'b000};
            assign wb_bulk_data       = m_data;
            assign wb_bulk_keep       = 32'hFFFF_FFFF;
            assign wb_bulk_last       = pop_last_q;
            assign wb_load_valid      = 1'b0;
            assign wb_load_owner_tag  = 32'd0;
            assign wb_load_layer_tag  = 32'd0;
            assign wb_load_word_index = 16'd0;
            assign wb_load_data       = 32'd0;
            assign wb_load_last       = 1'b0;
            assign pop_en      = bk_v & wb_bulk_ready;
            assign beat_pop    = pop_en;
            assign stream_last = pop_en & pop_last_q;
            assign stream_wait = bk_v & ~wb_bulk_ready;
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_legacy_ready = wb_load_ready;
            /* verilator lint_on UNUSEDSIGNAL */
        end else begin : g_legacy
            reg [2:0] wsel_q;
            wire lg_v = m_valid_q & st_stream;
            assign wb_bulk_valid      = 1'b0;
            assign wb_bulk_owner_tag  = 32'd0;
            assign wb_bulk_layer_tag  = 32'd0;
            assign wb_bulk_word_index = 16'd0;
            assign wb_bulk_data       = 256'd0;
            assign wb_bulk_keep       = 32'd0;
            assign wb_bulk_last       = 1'b0;
            assign wb_load_valid      = lg_v;
            assign wb_load_owner_tag  = owner_q;
            assign wb_load_layer_tag  = layer_q;
            assign wb_load_word_index = {1'b0, pop_cnt_q, wsel_q};
            assign wb_load_data       = m_data[32*wsel_q +: 32];
            assign wb_load_last       = pop_last_q & (wsel_q == 3'd7);
            wire lg_acc = lg_v & wb_load_ready;
            assign pop_en      = lg_acc & (wsel_q == 3'd7);
            assign beat_pop    = pop_en;
            assign stream_last = pop_en & pop_last_q;
            assign stream_wait = lg_v & ~wb_load_ready;
            always @(posedge clk) begin
                if (chk_ld_ok) wsel_q <= 3'd0;
                else if (lg_acc) wsel_q <= wsel_q + 3'd1;
            end
            /* verilator lint_off UNUSEDSIGNAL */
            wire unused_bulk_ready = wb_bulk_ready;
            /* verilator lint_on UNUSEDSIGNAL */
        end
    endgenerate

    // ------------------------------------------------------------------ outputs
    assign wl_req_ready       = rst_n & st_idle & ~fault_q;
    assign wl_done_valid      = st_done;
    assign wl_done_error      = done_err_q;
    assign wl_pf_data         = {pf_shift_w, pf_mult_w, pf_bias_w};
    assign wl_fault           = fault_q;
    assign wl_fault_code      = fcode_q;
    assign wl_progress        = progress_q;

    assign wb_cmd_valid       = cmd_v_q;
    assign wb_cmd_op          = bop_q;
    assign wb_cmd_owner_tag   = owner_q;
    assign wb_cmd_layer_tag   = layer_q;
    assign wb_cmd_rows        = rows_q;
    assign wb_cmd_words       = words_q;
    assign wb_cmd_load_mode   = (BULK != 0) ? 2'b01 : 2'b00;
    assign wb_cmd_rsp_ready   = st_rsp;
    assign wb_load_done_ready = st_ldone;

    assign rq_valid           = rq_valid_q;
    assign rq_addr            = {addr_q, 5'b00000};
    assign rq_beats           = {4'd0, rq_beats_q};
    assign rd_ready           = rdy_q;

endmodule

`default_nettype wire
