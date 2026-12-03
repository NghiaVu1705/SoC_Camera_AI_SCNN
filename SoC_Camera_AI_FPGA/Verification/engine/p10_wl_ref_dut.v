// p10_wl_ref_dut.v - contract-derived REFERENCE implementation of the P10 weight loader, written by the
// independent DV engineer from contract S3.1/S2.2/S1.4 only (never from the author's RTL).  Purpose: it
// validates the independent testbench tb_p10_weight_loader.v itself (a testbench that does not pass a second,
// independent implementation of the contract cannot arbitrate a disagreement with the author's RTL) and it is
// the mutation target of p10_wl_mutants.sh (every `ifdef MUT_* line plants one bug; the testbench must fail).
// It is NOT part of the product RTL and is never synthesised.  Behavioural style, same ports as the DUT.
//
// Behaviour (contract S3.1): LOAD_ARM = check bank FREE (else 0x0B, nothing issued), LOAD(op0,rows,48*rows,mode),
// pop reply, requests of 8 beats from WSTAGE_BASE+192*row0 (<=4 outstanding), 2-entry skid FIFO, bulk beats
// (word_index = 8*beat, keep all ones, last on the final beat), pop load_done, COMPUTE, pop reply, done.
// RELEASE = op2 + reply + done.  PARAM_FETCH = one 5-beat request at paddr&~31, 144-byte record -> pf word.
// Faults: rd_error / DMA silence of DMA_TIMEOUT cycles -> 0x07, bank errors / bank refusal for BANK_TIMEOUT
// cycles -> 0x09, unexpected rd_last / non-FREE bank / reserved op -> 0x0B, rows out of 1..512 -> 0x02.
`timescale 1ns/1ps
module p10_wl_ref_dut #(
    parameter integer BULK         = 1,
    parameter [31:0]  WSTAGE_BASE  = 32'h1020_0000,
    parameter integer DMA_TIMEOUT  = 1024,
    parameter integer BANK_TIMEOUT = 64,
    parameter integer MAX_OUT      = 4
) (
    input  wire         clk,
    input  wire         rst_n,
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
    localparam [3:0] S_IDLE = 0, S_LCHK = 1, S_LCMD = 2, S_LRSP = 3, S_LSTR = 4, S_LDPOP = 5, S_CCMD = 6, S_CRSP = 7,
                     S_DONE = 8, S_RCMD = 9, S_RRSP = 10, S_PREQ = 11, S_PWAIT = 12, S_FAULT = 15;
`ifdef MUT_DMA_TO_HI
    localparam integer DTO = 1100;
`elsif MUT_DMA_TO_LO
    localparam integer DTO = 900;
`else
    localparam integer DTO = DMA_TIMEOUT;
`endif
`ifdef MUT_BTO_HI
    localparam integer BTO = 128;
`elsif MUT_BTO_LO
    localparam integer BTO = 30;
`else
    localparam integer BTO = BANK_TIMEOUT;
`endif
`ifdef MUT_OUT5
    localparam integer MOUT = MAX_OUT + 1;
`else
    localparam integer MOUT = MAX_OUT;
`endif
`ifdef MUT_REQ7
    localparam integer RQN = 7;
`else
    localparam integer RQN = 8;
`endif

    reg [3:0]   st;
    reg [1:0]   op_q;
    reg [11:0]  row0_q;
    reg [9:0]   rows_q;
    reg [31:0]  own_q, lay_q, pad_q;
    reg         fault_q;
    reg [7:0]   fcode_q;
    reg         prog_q;
    reg         done_v;
    reg         done_err;
    reg [743:0] pf_q;
    // stream bookkeeping
    reg [15:0]  tot_q;          // 6*rows
    reg [15:0]  req_done;       // beats covered by issued requests
    reg         rq_v;
    reg [31:0]  rq_a;
    reg [7:0]   rq_n;
    reg [3:0]   out_cnt;
    reg [7:0]   lenq [0:7];
    reg [2:0]   lq_h, lq_t;
    reg [3:0]   lq_n;
    reg [7:0]   rbeat;
    reg [255:0] fm0, fm1;
    reg [1:0]   fcnt;
    reg [15:0]  pushed;         // beats pushed to the bank (bulk)
    reg [2:0]   ser;            // legacy serialiser word within the beat
    reg         rdy_q;
    reg [1279:0] pbuf;
    reg [2:0]   pcnt;
    reg [15:0]  dto;
    reg [7:0]   bto;
    reg [7:0]   slow;
    reg [7:0]   ft_age;
    reg         cmd_v;
    reg [1:0]   cmd_op;
    reg [7:0]   cool;
    reg [7:0]   hbc;
    reg [7:0]   err_cnt;
    reg [7:0]   nf_cnt;
    reg         dbl;        // second done pulse (mutant only)
    reg [11:0]  fage;       // cycles since the fault (mutant only)
    reg [9:0]   rqw;        // cycles a request waits for rq_ready (mutant only)
    reg [7:0]   rspw;       // cycles a bank reply is awaited (mutant only)

    wire idle = (st == S_IDLE);
    wire hs_req = wl_req_valid && wl_req_ready;
    wire hs_cmd = wb_cmd_valid && wb_cmd_ready;
    wire hs_rsp = wb_cmd_rsp_valid && wb_cmd_rsp_ready;
    wire rd_hs  = rd_valid && rdy_q;
    wire hs_rq  = rq_v && rq_ready;

`ifdef MUT_B2B_SLOW
    assign wl_req_ready  = rst_n && idle && !fault_q && (cool == 8'd0);
`elsif MUT_REQRDY_COMB
    assign wl_req_ready  = rst_n && idle && !fault_q && wl_req_valid;       // planted bug: ready depends on valid
`else
    assign wl_req_ready  = rst_n && idle && !fault_q;
`endif
`ifdef MUT_DONE_DROP
    reg [3:0] done_age;
    assign wl_done_valid = done_v && (done_age < 3);
`else
    assign wl_done_valid = done_v;
`endif
`ifdef MUT_DONE_ERR
    assign wl_done_error = done_v;
`else
    assign wl_done_error = done_err;
`endif
    assign wl_pf_data    = pf_q;
    assign wl_fault      = fault_q;
    assign wl_fault_code = fcode_q;
`ifdef MUT_NOPROG
    assign wl_progress   = 1'b0;
`else
    assign wl_progress   = prog_q;
`endif

    // ---------------- bank command channel
`ifdef MUT_COMPUTE_EARLY
    wire early_cmd = (st == S_LSTR) && (pushed == 16'd3) && (BULK != 0);
    assign wb_cmd_valid     = cmd_v | early_cmd;
    assign wb_cmd_op        = cmd_v ? cmd_op : 2'd1;
`else
    assign wb_cmd_valid     = cmd_v;
    assign wb_cmd_op        = cmd_op;
`endif
`ifdef MUT_REL_TAG0
    assign wb_cmd_owner_tag = (cmd_op == 2'd2) ? 32'd0 : own_q;
`else
    assign wb_cmd_owner_tag = own_q;
`endif
`ifdef MUT_COMPUTE_TAGS
    assign wb_cmd_layer_tag = (cmd_op == 2'd1) ? 32'd0 : lay_q;
`else
    assign wb_cmd_layer_tag = lay_q;
`endif
    assign wb_cmd_rows      = rows_q;
`ifdef MUT_WORDS
    assign wb_cmd_words     = 48 * rows_q + 16'd1;
`else
    assign wb_cmd_words     = 48 * rows_q;
`endif
`ifdef MUT_LOAD_MODE
    assign wb_cmd_load_mode = (BULK != 0) ? 2'b00 : 2'b01;
`else
    assign wb_cmd_load_mode = (BULK != 0) ? 2'b01 : 2'b00;
`endif
    assign wb_cmd_rsp_ready = (st == S_LRSP) || (st == S_CRSP) || (st == S_RRSP);
`ifdef MUT_LOADDONE_NOPOP
    assign wb_load_done_ready = 1'b0;
`else
    assign wb_load_done_ready = (st == S_LDPOP);
`endif

    // ---------------- weight stream
    wire stream = (st == S_LSTR);
    wire have = (fcnt != 0);
`ifdef MUT_BEAT_SWAP
    wire [255:0] hd = {fm0[127:0], fm0[255:128]};
`else
    wire [255:0] hd = fm0;
`endif
    assign wb_bulk_valid      = (BULK != 0) && stream && have;
    assign wb_bulk_data       = hd;
`ifdef MUT_WIDX
    assign wb_bulk_word_index = 16 * pushed;
`else
    assign wb_bulk_word_index = 8 * pushed;
`endif
`ifdef MUT_KEEP
    assign wb_bulk_keep       = 32'hFFFF_FFFE;
`else
    assign wb_bulk_keep       = 32'hFFFF_FFFF;
`endif
`ifdef MUT_LASTOFF
    assign wb_bulk_last       = (pushed == tot_q - 2);
`else
    assign wb_bulk_last       = (pushed == tot_q - 1);
`endif
`ifdef MUT_TAGSWAP
    assign wb_bulk_owner_tag  = lay_q;
    assign wb_bulk_layer_tag  = own_q;
`else
    assign wb_bulk_owner_tag  = own_q;
    assign wb_bulk_layer_tag  = lay_q;
`endif
    assign wb_load_valid      = (BULK == 0) && stream && have;
    assign wb_load_owner_tag  = (BULK == 0) ? own_q : 32'd0;
    assign wb_load_layer_tag  = (BULK == 0) ? lay_q : 32'd0;
    assign wb_load_word_index = (BULK == 0) ? (16'd8 * pushed + ser) : 16'd0;
`ifdef MUT_LEG_ORDER
    assign wb_load_data       = (BULK == 0) ? fm0[32*(7-ser) +: 32] : 32'd0;
`else
    assign wb_load_data       = (BULK == 0) ? fm0[32*ser +: 32] : 32'd0;
`endif
    assign wb_load_last       = (BULK == 0) && (pushed == tot_q - 1) && (ser == 3'd7);

    wire bk_hs = (BULK != 0) ? (wb_bulk_valid && wb_bulk_ready) : (wb_load_valid && wb_load_ready);
    wire pop   = bk_hs && ((BULK != 0) || ser == 3'd7);

    // ---------------- DDR requester
    assign rq_valid = rq_v;
    assign rq_addr  = rq_a;
    assign rq_beats = rq_n;
`ifdef MUT_RDY_COMB
    assign rd_ready = rdy_q | ~rd_valid;                                     // planted bug: not registered
`else
    assign rd_ready = rdy_q;
`endif

    function [743:0] pfw;
        input [1151:0] rec;
        integer i;
        reg [743:0] r;
        begin
            r = 744'd0;
            for (i = 0; i < 12; i = i + 1) begin
`ifdef MUT_PF_BIAS
                r[32*i +: 32]       = rec[32*(11-i) +: 32];
`else
                r[32*i +: 32]       = rec[32*i +: 32];
`endif
`ifdef MUT_PF_MULT
                r[384 + 24*i +: 24] = rec[32*(13+i) +: 24];
`else
                r[384 + 24*i +: 24] = rec[32*(12+i) +: 24];
`endif
`ifdef MUT_PF_SHIFT
                r[672 + 6*i +: 6]   = {1'b0, rec[32*(24+i) +: 5]};
`else
                r[672 + 6*i +: 6]   = rec[32*(24+i) +: 6];
`endif
            end
            pfw = r;
        end
    endfunction

    // power-up values (simulation only): lets the reset-omission mutants differ from the reference only on later resets
    initial begin
        st = S_IDLE; fault_q = 1'b0; fcode_q = 8'd0; done_v = 1'b0; done_err = 1'b0; rq_v = 1'b0; cmd_v = 1'b0;
        out_cnt = 4'd0; fcnt = 2'd0; prog_q = 1'b0; lq_h = 3'd0; lq_t = 3'd0; lq_n = 4'd0; rbeat = 8'd0;
        pushed = 16'd0; ser = 3'd0; rdy_q = 1'b1; pcnt = 3'd0; dto = 16'd0; bto = 8'd0; slow = 8'd0; ft_age = 8'd0;
        cool = 8'd0; hbc = 8'd0; err_cnt = 8'd0; nf_cnt = 8'd0; rqw = 10'd0; rspw = 8'd0; dbl = 1'b0; fage = 12'd0;
        pf_q = 744'd0; tot_q = 16'd0; req_done = 16'd0;
    end

    reg [3:0]  out_next;
    reg [1:0]  fcnt_nx;
    reg        fire_fault;
    reg [7:0]  fire_code;
    reg        exp_last;
    reg [7:0]  curlen;
    reg [15:0] left_tmp;
    reg [31:0] a_tmp;
    reg [7:0]  n_tmp;
    reg        push_now;

    task flt;
        input [7:0] code;
        begin
            if (!fault_q && !fire_fault) begin fire_fault = 1'b1; fire_code = code; end
        end
    endtask

    always @(posedge clk) begin
        if (!rst_n) begin
`ifdef MUT_RST_ST
            // planted bug: reset does not return the FSM to idle while a weight stream is running
            if (st != S_LSTR) st <= S_IDLE;
`else
            st <= S_IDLE;
`endif
`ifdef MUT_RST_FAULT
            // planted bug: reset does not clear the sticky fault
`else
            fault_q <= 1'b0; fcode_q <= 8'd0;
`endif
`ifdef MUT_RST_DONE
            // planted bug: reset does not clear a pending done
`else
            done_v <= 1'b0;
`endif
            prog_q <= 1'b0; done_err <= 1'b0;
`ifdef MUT_RST_RQV
            // planted bug: reset does not drop a presented DDR request
`else
            rq_v <= 1'b0;
`endif
`ifdef MUT_STALE_OUT
            // planted bug: the outstanding counter survives a reset (and is not re-initialised by the next job)
`else
            out_cnt <= 4'd0;
`endif
            lq_h <= 3'd0; lq_t <= 3'd0; lq_n <= 4'd0; rbeat <= 8'd0;
`ifdef MUT_STALE_FIFO
            // planted bug: the skid FIFO survives a reset (and is not re-initialised by the next job)
`else
            fcnt <= 2'd0;
`endif
            pushed <= 16'd0; ser <= 3'd0; rdy_q <= 1'b1; pcnt <= 3'd0; dto <= 16'd0; bto <= 8'd0; cmd_v <= 1'b0;
            slow <= 8'd0; ft_age <= 8'd0; cool <= 8'd0; hbc <= 8'd0; err_cnt <= 8'd0; nf_cnt <= 8'd0;
            rqw <= 10'd0; rspw <= 8'd0; dbl <= 1'b0; fage <= 12'd0;
`ifdef MUT_DONE_DROP
            done_age <= 4'd0;
`endif
        end else begin
            fire_fault = 1'b0; fire_code = 8'd0;
            prog_q <= hs_req | hs_rq | rd_hs | bk_hs | hs_cmd | hs_rsp | (wb_load_done_valid && wb_load_done_ready) |
                      (wl_done_valid && wl_done_ready);
`ifdef MUT_PROG_HB
            if (st != S_IDLE && st != S_DONE && st != S_FAULT && (dto[4:0] == 5'd31)) prog_q <= 1'b1;
`endif
`ifdef MUT_PROG_IDLE
            hbc <= hbc + 8'd1;
            if (st == S_IDLE && hbc[5:0] == 6'd63) prog_q <= 1'b1;
`endif
`ifdef MUT_DONE_DROP
            if (done_v) done_age <= done_age + 4'd1; else done_age <= 4'd0;
`endif
`ifdef MUT_B2B_SLOW
            if (cool != 0) cool <= cool - 8'd1;
`endif
`ifdef MUT_RQ_STALL_FAULT
            // planted bug: a request that waits more than 200 cycles for rq_ready is treated as a DMA fault
            if (rq_v && !rq_ready) begin rqw <= rqw + 10'd1; if (rqw == 10'd200) flt(8'h07); end else rqw <= 10'd0;
`endif
`ifdef MUT_RSP_TO
            // planted bug: a bank reply awaited for more than 20 cycles is an error
            if (st == S_LRSP || st == S_CRSP || st == S_RRSP || st == S_LDPOP) begin
                rspw <= rspw + 8'd1; if (rspw == 8'd20) flt(8'h09);
            end else rspw <= 8'd0;
`endif
            // --------------------------------------------------------- job accept
            if (hs_req) begin
                op_q <= wl_req_op; row0_q <= wl_req_row0; rows_q <= wl_req_rows; own_q <= wl_req_owner;
                lay_q <= wl_req_layer; pad_q <= wl_req_paddr;
                tot_q <= 6 * wl_req_rows;
                dto <= 16'd0; bto <= 8'd0; pcnt <= 3'd0; nf_cnt <= 8'd0; err_cnt <= 8'd0;
                case (wl_req_op)
                    2'd0: begin
                        if (wl_req_rows == 10'd0 || wl_req_rows > 10'd512) begin st <= S_FAULT; fault_q <= 1'b1; fcode_q <= 8'h02; end
                        else st <= S_LCHK;
`ifdef MUT_SLOW
                        slow <= 8'd40;
`endif
                    end
                    2'd1: begin
`ifdef MUT_REL_SLOW
                        st <= S_RCMD; cmd_v <= 1'b0; cmd_op <= 2'd2; slow <= 8'd20;
`else
                        st <= S_RCMD; cmd_v <= 1'b1; cmd_op <= 2'd2;
`endif
                    end
                    2'd2: begin
                        st <= S_PREQ; rq_v <= 1'b1;
`ifdef MUT_PF_NOALIGN
                        rq_a <= wl_req_paddr;
`else
                        rq_a <= {wl_req_paddr[31:5], 5'd0};
`endif
`ifdef MUT_PF_4BEAT
                        rq_n <= 8'd4;
`else
                        rq_n <= 8'd5;
`endif
                    end
                    default: begin st <= S_FAULT; fault_q <= 1'b1; fcode_q <= 8'h0B; end
                endcase
            end
            // --------------------------------------------------------- LOAD_ARM
            if (st == S_LCHK) begin
                if (slow != 0) slow <= slow - 8'd1;
                else begin
`ifdef MUT_NOFREE
                    if (1'b0) begin
`elsif MUT_NOFREE_SOFT
                    if (wb_bank_state == 3'd1) begin
`elsif MUT_NOFREE_LATE
                    if (wb_bank_state != 3'd0 && nf_cnt != 8'd12) begin
                        nf_cnt <= nf_cnt + 8'd1;
                    end else if (wb_bank_state != 3'd0) begin
`else
                    if (wb_bank_state != 3'd0) begin
`endif
                        flt(8'h0B);
                    end else begin
                        st <= S_LCMD; cmd_v <= 1'b1; cmd_op <= 2'd0;
                    end
                end
            end
`ifdef MUT_CMD_DROP
            // planted bug: valid is withdrawn when the bank is not ready in the cycle it was presented
            if (st == S_LCMD && cmd_v && !hs_cmd && wb_cmd_valid && !wb_cmd_ready) cmd_v <= 1'b0;
`endif
            if (st == S_LCMD && hs_cmd) begin
                cmd_v <= 1'b0; st <= S_LRSP;
            end
            if (st == S_LRSP && hs_rsp) begin
                if (wb_cmd_rsp_error != 4'd0 || wb_cmd_rsp_op != 2'd0) flt(8'h09);
                else begin
                    st <= S_LSTR;
                    req_done <= 16'd0; lq_h <= 3'd0; lq_t <= 3'd0; lq_n <= 4'd0; rbeat <= 8'd0; pushed <= 16'd0;
`ifndef MUT_STALE_FIFO
                    fcnt <= 2'd0;
`endif
`ifndef MUT_STALE_OUT
                    out_cnt <= 4'd0;
`endif
                    ser <= 3'd0; rdy_q <= 1'b1; dto <= 16'd0; bto <= 8'd0;
                    // first request
                    rq_v <= 1'b1; rq_a <= WSTAGE_BASE + 192 * row0_q;
                    rq_n <= (tot_q < RQN) ? tot_q[7:0] : RQN;
                end
            end
            if (st == S_LSTR) begin
                // ---- request generator
                if (hs_rq) begin
                    out_next = out_cnt + 4'd1;
                    lenq[lq_t] <= rq_n; lq_t <= lq_t + 3'd1; lq_n <= lq_n + 4'd1;
                    left_tmp = tot_q - req_done - rq_n;
                    a_tmp = rq_a + 32 * rq_n;
                    n_tmp = (left_tmp < RQN) ? left_tmp[7:0] : RQN;
`ifdef MUT_4K_SPLIT
                    // planted bug: a request crossing a 4 KiB boundary is cut at the boundary
                    if (({20'd0, a_tmp[11:0]} + 32 * n_tmp) > 32'd4096) n_tmp = (32'd4096 - a_tmp[11:0]) / 32;
`endif
`ifdef MUT_ADDR_LAST
                    // planted bug: the final partial request starts one beat late
                    if (left_tmp < RQN) a_tmp = a_tmp + 32;
`endif
                    req_done <= req_done + rq_n;
                    rq_a <= a_tmp; rq_n <= n_tmp;
                    rq_v <= (left_tmp != 0) && (out_next < MOUT);
                end else begin
                    out_next = out_cnt;
                    if (!rq_v && (tot_q != req_done) && (out_cnt < MOUT)) begin
                        left_tmp = tot_q - req_done;
                        n_tmp = (left_tmp < RQN) ? left_tmp[7:0] : RQN;
                        rq_v <= 1'b1; rq_n <= n_tmp;
                    end
                end
                // ---- beats from the DDR
                push_now = 1'b0;
`ifdef MUT_ERR_LATE
                if (rd_hs && err_cnt == 8'd0) begin
`else
                if (rd_hs) begin
`endif
                    curlen = lenq[lq_h];
                    exp_last = (rbeat == curlen - 1);
                    if (rd_error) begin
`ifdef MUT_NOERR
                        push_now = 1'b1;
`elsif MUT_ERRCODE
                        flt(8'h09);
`elsif MUT_ERR_LATE
                        err_cnt <= 8'd8;
`else
                        flt(8'h07);
`endif
                    end
`ifdef MUT_LASTIGN
                    else begin
                        push_now = 1'b1;
                    end
`else
                    else if (rd_last != exp_last) flt(8'h0B);
                    else push_now = 1'b1;
`endif
                    if (push_now) begin
                        if (exp_last) begin
                            rbeat <= 8'd0; lq_h <= lq_h + 3'd1; lq_n <= lq_n - 4'd1;
`ifndef MUT_OUT_EARLY
                            out_next = out_next - 4'd1;
`endif
                        end else rbeat <= rbeat + 8'd1;
`ifdef MUT_OUT_EARLY
                        // planted bug: the request is counted as retired at its FIRST beat
                        if (rbeat == 8'd0) out_next = out_next - 4'd1;
`endif
                    end
                end
`ifdef MUT_ERR_LATE
                if (err_cnt != 0) begin
                    err_cnt <= err_cnt - 8'd1;
                    if (err_cnt == 8'd1) flt(8'h07);
                end
`endif
                out_cnt <= out_next;
                // ---- fifo push / pop
                fcnt_nx = fcnt;
                if (push_now && pop) begin
`ifdef MUT_SKID_DROP
                    // planted bug: a simultaneous push/pop loses the new beat
`else
                    if (fcnt == 2'd1) fm0 <= rd_data;
                    else begin fm0 <= fm1; fm1 <= rd_data; end
`endif
                end else if (push_now) begin
                    if (fcnt == 2'd0) fm0 <= rd_data; else fm1 <= rd_data;
                    fcnt_nx = fcnt + 2'd1;
                end else if (pop) begin
                    fm0 <= fm1; fcnt_nx = fcnt - 2'd1;
                end
`ifdef MUT_SKID_DROP
                if (push_now && pop) fcnt_nx = fcnt - 2'd1;
`endif
                fcnt <= fcnt_nx;
`ifdef MUT_FIFO_OVERFLOW
                rdy_q <= 1'b1;               // planted bug: rd_ready ignores the FIFO fill level
`else
                rdy_q <= (fcnt_nx <= 2'd1);
`endif
                // ---- bank side
                if (BULK != 0) begin
                    if (pop) pushed <= pushed + 16'd1;
`ifdef MUT_IDX_STALL
                    else if (wb_bulk_valid && !wb_bulk_ready) pushed <= pushed + 16'd1;   // planted bug
`endif
                end else begin
                    if (bk_hs) begin
                        ser <= ser + 3'd1;
                        if (ser == 3'd7) pushed <= pushed + 16'd1;
                    end
                end
                // ---- timeouts
                if (out_cnt != 0 && rdy_q && !rd_valid) dto <= dto + 16'd1;
                else if (rd_hs || out_cnt == 0) dto <= 16'd0;
                if (out_cnt != 0 && rdy_q && !rd_valid && dto == DTO - 1) flt(8'h07);
                if (wb_bulk_valid && !wb_bulk_ready || wb_load_valid && !wb_load_ready) begin
                    bto <= bto + 8'd1;
                    if (bto == BTO - 1) flt(8'h09);
                end else bto <= 8'd0;
                // ---- end of stream
                if (pop && pushed == tot_q - 1) st <= S_LDPOP;
            end
            if (st == S_LDPOP && wb_load_done_valid && wb_load_done_ready) begin
                if (wb_load_done_error != 4'd0) flt(8'h09);
`ifdef MUT_NOCOMPUTE
                else begin st <= S_DONE; done_v <= 1'b1; done_err <= 1'b0; end
`else
                else begin st <= S_CCMD; cmd_v <= 1'b1; cmd_op <= 2'd1; end
`endif
            end
            if (st == S_CCMD && hs_cmd) begin cmd_v <= 1'b0; st <= S_CRSP; end
            if (st == S_CRSP && hs_rsp) begin
                if (wb_cmd_rsp_error != 4'd0) flt(8'h09);
                else if (wb_cmd_rsp_op != 2'd1) flt(8'h0B);
                else begin st <= S_DONE; done_v <= 1'b1; done_err <= 1'b0; end
            end
`ifdef MUT_DONE_EARLY
            // planted bug: done is raised when the COMPUTE command is accepted, before its reply was popped
            if (st == S_CCMD && hs_cmd) done_v <= 1'b1;
`endif
            // --------------------------------------------------------- RELEASE
`ifdef MUT_REL_SLOW
            if (st == S_RCMD && !cmd_v) begin
                if (slow != 0) slow <= slow - 8'd1; else cmd_v <= 1'b1;
            end
`endif
            if (st == S_RCMD && hs_cmd) begin cmd_v <= 1'b0; st <= S_RRSP; end
            if (st == S_RRSP && hs_rsp) begin
                if (wb_cmd_rsp_error != 4'd0 || wb_cmd_rsp_op != 2'd2) flt(8'h09);
                else begin st <= S_DONE; done_v <= 1'b1; done_err <= 1'b0; end
            end
            // --------------------------------------------------------- PARAM_FETCH
            if (st == S_PREQ && hs_rq) begin rq_v <= 1'b0; st <= S_PWAIT; end
            if (st == S_PWAIT) begin
                if (rd_hs) begin
                    if (rd_error) flt(8'h07);
`ifndef MUT_LASTIGN
                    else if (rd_last != (pcnt == 3'd4)) flt(8'h0B);
`endif
                    else begin
                        pbuf[256*pcnt +: 256] <= rd_data;
                        pcnt <= pcnt + 3'd1;
                        if (pcnt == 3'd4) begin
                            pf_q <= pfw(({rd_data, pbuf[1023:0]} >> (8 * pad_q[4:0])) & {1152{1'b1}});
                            st <= S_DONE; done_v <= 1'b1; done_err <= 1'b0; dto <= 16'd0;
                        end
                    end
                end
                if (!rd_valid) dto <= dto + 16'd1; else dto <= 16'd0;
                if (!rd_valid && dto == DTO - 1) flt(8'h07);
            end
            // --------------------------------------------------------- done pop
`ifdef MUT_DONE_TWICE
            // planted bug: a second done pulse follows the pop of every done
            if (dbl) begin done_v <= 1'b1; dbl <= 1'b0; end
            if (st == S_IDLE && done_v && wl_done_ready) done_v <= 1'b0;
`endif
            if (st == S_DONE && wl_done_valid && wl_done_ready) begin
                done_v <= 1'b0; st <= S_IDLE;
`ifdef MUT_DONE_TWICE
                dbl <= 1'b1;
`endif
`ifdef MUT_B2B_SLOW
                cool <= 8'd20;
`endif
`ifdef MUT_PF_UNSTABLE
                pf_q <= 744'd0;
`endif
            end
            // --------------------------------------------------------- fault
            if (fire_fault) begin
                st <= S_FAULT; fault_q <= 1'b1; fcode_q <= fire_code; cmd_v <= 1'b0; rq_v <= 1'b0;
`ifdef MUT_ABORT
                cmd_v <= 1'b1; cmd_op <= 2'd3;       // planted bug: silent ABORT recovery (removed by contract S3.1)
`endif
            end
`ifdef MUT_ABORT
            if (st == S_FAULT && hs_cmd) cmd_v <= 1'b0;
`endif
`ifdef MUT_POST_FAULT_REQ
            if (st == S_FAULT && ft_age < 8'd200) begin
                ft_age <= ft_age + 8'd1;
                if (ft_age > 8'd10 && !rq_v) begin rq_v <= 1'b1; rq_a <= WSTAGE_BASE; rq_n <= 8'd1; end
                if (hs_rq) rq_v <= 1'b0;
            end
`endif
`ifdef MUT_FAULT_NOSTICKY
            if (fault_q) begin
                ft_age <= ft_age + 8'd1;
                if (ft_age == 8'd20) fault_q <= 1'b0;
            end
`endif
`ifdef MUT_FCODE_OVERWRITE
            // planted bug: a later cause (time-out of the aborted request, 0x04) replaces the first cause
            if (fault_q) begin
                fage <= fage + 12'd1;
                if (fage == 12'd1100) fcode_q <= 8'h04;
            end
`endif
            if (st == S_FAULT) begin rdy_q <= 1'b1; end
        end
    end
endmodule
