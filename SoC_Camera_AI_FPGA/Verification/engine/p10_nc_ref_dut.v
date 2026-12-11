// p10_nc_ref_dut.v - behavioural reference DUT + mutants used ONLY to qualify the independent testbench
// tb_p10_nonconv_exec.v (BLOCK NC).  It is written from the contract (S1.7, S2.2, S3 common, S7.4) and the
// interface notes of the non-conv executor (fault code table, hand-off port list); it is NOT the author RTL
// and shares no code with it.  Not synthesizable (stores the whole tensor in an array); never part of any RTL
// file list.  With MUT = 0 the TB must PASS on it; every MUT != 0 injects exactly one defect and the TB must FAIL
// on it (run through Verification/engine/run_nonconv_exec_tb.sh --mutants).
//
// Mutants (MUT):  1 rounding floor(sum/36)                    2 channel boundary shifted by one byte
//   3 reads 107 beats                    4 reads 109 beats                5 result written one beat late
//   6 only two result beats              7 write mask inverted            8 done after 2 of 3 acks
//   9 busy drops with done_valid        10 done_valid not held            11 duplicate completion after pop
//  12 rd_error -> code 0x09             13 negative bytes not checked     14 time-out at half the limit
//  15 time-out at twice the limit       16 no read time-out               17 progress heartbeat while waiting
//  18 rq_valid depends on rq_ready      19 rd_ready depends on rd_valid   20 fault not sticky
//  21 fault code changes after 10 cycles  22 reset does not clear fault   23 start while busy ignored
//  24 unaligned dst accepted            25 in_w = 7 accepted              26 MEAN2 profile accepted as MEAN36
//  27 busy raised 5 cycles late         28 sums not cleared between jobs  29 write payload changes while waiting
//  31 request valid dropped after one cycle  33 no progress for write beats   34 rd_last position not checked
//  35 completion without write ignored  36 wr_err ignored                 37 rd_error ignored
//  39 rd_error junk (rd_valid=0) faults 40 keeps issuing after a fault    42 request address wraps at 4 KiB
//  43 request address bit 31 dropped    44 first request has 17 beats     45 wq_last stuck at 0
//  47 byte bit 6 ignored in sums        49 last 12 channels not computed  50 done after the first ack
//  51 write address wraps at 4 KiB      52 start while busy accepted without fault but restarts the job
//  53 fault code 0x0B for geometry errors   54 time-out fault code 0x09   55 DMA time-out counter not restarted by beats
//  56 rq_beats depends on rq_ready (harmless comb. path)    57 wq_addr depends on wq_ready (harmless comb. path)
//  58 negative check only on bytes 0..15 of a beat    59 negative check skips the last beat    60 12-bit sum
//  61 rd_error on the last beat of a request ignored  62 data (negative byte) check ahead of rd_error
//  63 nc_start presented during dp reset is latched   64 wr_err one cycle after the last completion ignored
`timescale 1ns/1ps
module p10_nc_ref_dut #(
    parameter integer DMA_TIMEOUT = 1024,
    parameter integer MAX_WR_OUT  = 16,
    parameter integer MUT         = 0
) (
    input  wire         clk,
    input  wire         rst_n,
    input  wire         nc_start,
    input  wire [7:0]   nc_node,
    input  wire [3:0]   nc_op,
    input  wire [3:0]   nc_profile,
    input  wire [7:0]   nc_c,
    input  wire [9:0]   nc_h,
    input  wire [9:0]   nc_w,
    input  wire [7:0]   nc_cin,
    input  wire [9:0]   nc_in_h,
    input  wire [9:0]   nc_in_w,
    input  wire [31:0]  nc_src_a_base,
    input  wire [31:0]  nc_dst_base,
    input  wire [7:0]   nc_flags,
    input  wire [31:0]  nc_src_b_base,
    input  wire [31:0]  nc_param_w0,
    input  wire [31:0]  nc_param_w1,
    input  wire [31:0]  nc_param_w2,
    input  wire [31:0]  nc_param_w3,
    input  wire [1:0]   nc_model,
    input  wire [15:0]  nc_frame_id,
    input  wire [839:0] nc_frame_cfg,
    output wire         nc_busy,
    output wire         nc_done_valid,
    input  wire         nc_done_ready,
    output wire         nc_fault,
    output wire [7:0]   nc_fault_code,
    output wire         nc_progress,
    output wire         rq_valid,
    input  wire         rq_ready,
    output wire [31:0]  rq_addr,
    output wire [7:0]   rq_beats,
    input  wire         rd_valid,
    output wire         rd_ready,
    input  wire [255:0] rd_data,
    input  wire         rd_last,
    input  wire         rd_error,
    output wire         wq_valid,
    input  wire         wq_ready,
    output wire [31:0]  wq_addr,
    output wire [255:0] wq_data,
    output wire [31:0]  wq_mask,
    output wire         wq_last,
    input  wire         wr_done,
    input  wire         wr_err
);
    localparam [2:0] S_IDLE = 3'd0, S_RUN = 3'd1, S_PROC = 3'd2, S_WR = 3'd3, S_DONE = 3'd4, S_FLT = 3'd5;
    localparam integer TO = (MUT == 14) ? DMA_TIMEOUT / 2 : (MUT == 15) ? DMA_TIMEOUT * 2 : DMA_TIMEOUT;
    localparam integer NREQ  = 7;
    localparam integer TOTAL = (MUT == 3) ? 107 : (MUT == 4) ? 109 : 108;
    localparam integer NW    = (MUT == 6) ? 2 : 3;

    reg [2:0]   st;
    reg         busy_q, dv_q, flt_q, prog_q;
    reg [7:0]   code_q;
    reg         rqv_q;
    reg [31:0]  rqa_q;
    reg [7:0]   rqb_q;
    reg         rdr_q;
    reg         wqv_q;
    reg [31:0]  wqa_q;
    reg [255:0] wqd_q;
    reg [31:0]  src_q, dst_q;
    integer     next_req, exp_req, exp_beat, total_beats, outst;
    integer     tmo, wr_issued, wr_outst, wr_acked, hb_cnt, busy_delay, st_cnt, dv_age, flt_age, extra_dv;
    reg [7:0]   tens [0:3455];
    reg [7:0]   res  [0:95];
    integer     acc  [0:95];
    reg [15:0]  lfsr;
    integer     k;
    initial begin
        if (MUT == 22) begin flt_q = 1'b0; st = S_IDLE; code_q = 8'h00; end
    end

    function integer req_beats_of;
        input integer idx;
        begin
            if (idx == NREQ - 1) req_beats_of = (MUT == 3) ? 11 : (MUT == 4) ? 14 : 12;
            else if (idx == 0 && MUT == 44) req_beats_of = 17;
            else req_beats_of = 16;
        end
    endfunction

    // combinational mutants of the outputs
    wire rq_pend = (st == S_RUN) && !rqv_q && (next_req < NREQ) && (outst < 2);
    assign rq_valid      = rqv_q | ((MUT == 18) ? (rq_ready & rq_pend) : 1'b0);
    assign rq_addr       = rqa_q;
    assign rq_beats      = rqb_q ^ {7'b0, (MUT == 56) ? (rq_ready & ~rqv_q) : 1'b0};
    assign rd_ready      = rdr_q | ((MUT == 19) ? rd_valid : 1'b0);
    assign wq_valid      = wqv_q;
    assign wq_addr       = wqa_q ^ {31'b0, (MUT == 57) ? (wq_ready & ~wqv_q) : 1'b0};
    assign wq_data       = wqd_q;
    assign wq_mask       = (MUT == 7) ? 32'h0000_0000 : 32'hFFFF_FFFF;
    assign wq_last       = (MUT == 45) ? 1'b0 : 1'b1;
    assign nc_busy       = busy_q;
    assign nc_done_valid = dv_q ^ ((MUT == 32) ? (nc_done_ready & !dv_q & (st == S_IDLE)) : 1'b0);
    assign nc_fault      = flt_q;
    assign nc_fault_code = code_q;
    assign nc_progress   = prog_q;

    integer c, j, sum, nb, bsel;
    reg        fault_now, ev, valid_cfg, neg_seen;
    reg [7:0]  fcode;
    reg [255:0] tmpbeat;
    reg [31:0] off;

    always @(posedge clk) begin
        if (!rst_n) begin
            lfsr <= 16'hACE1;
            rqv_q <= 1'b0; rdr_q <= 1'b0; wqv_q <= 1'b0; dv_q <= 1'b0; prog_q <= 1'b0;
            if (MUT == 63 && nc_start) begin
                busy_q <= 1'b1; flt_q <= 1'b0; code_q <= 8'h00; st <= S_RUN;      // start latched although dp reset is active
            end else
            if (MUT == 22) begin
                busy_q <= flt_q ? 1'b1 : 1'b0;      // fault flop survives the reset
                if (!flt_q) st <= S_IDLE;
            end else begin
                busy_q <= 1'b0; flt_q <= 1'b0; code_q <= 8'h00; st <= S_IDLE;
            end
            next_req = 0; exp_req = 0; exp_beat = 0; total_beats = 0; outst = 0; tmo = 0;
            wr_issued = 0; wr_outst = 0; wr_acked = 0; hb_cnt = 0; busy_delay = 0; st_cnt = 0; dv_age = 0;
            flt_age = 0; extra_dv = 0;
            if (MUT != 28) for (c = 0; c < 96; c = c + 1) acc[c] = 0;
            rqa_q <= 32'd0; rqb_q <= 8'd0; wqa_q <= 32'd0; wqd_q <= 256'd0;
            src_q <= 32'd0; dst_q <= 32'd0;
        end else begin
            lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
            prog_q <= 1'b0;
            ev = 1'b0; fault_now = 1'b0; fcode = 8'h00;
            // ---------------------------------------------------------------- start
            if (nc_start) begin
                if (st == S_IDLE) begin
                    valid_cfg = (nc_op == 4'd3) &&
                                (nc_profile == 4'd5 || (MUT == 26 && nc_profile == 4'd6)) &&
                                (nc_c == 8'd96) && (nc_cin == 8'd96) && (nc_h == 10'd1) && (nc_w == 10'd1) &&
                                (nc_in_h == 10'd6) && (nc_in_w == 10'd6 || (MUT == 25 && nc_in_w == 10'd7)) &&
                                (nc_src_a_base[4:0] == 5'd0) && (nc_dst_base[4:0] == 5'd0 || MUT == 24);
                    if (!valid_cfg) begin
                        fault_now = 1'b1; fcode = (MUT == 53) ? 8'h0B : 8'h02;
                    end else begin
                        st <= S_RUN; busy_q <= (MUT == 27) ? 1'b0 : 1'b1; busy_delay = (MUT == 27) ? 5 : 0;
                        src_q <= nc_src_a_base; dst_q <= nc_dst_base;
                        next_req = 0; exp_req = 0; exp_beat = 0; total_beats = 0; outst = 0; tmo = 0;
                        wr_issued = 0; wr_outst = 0; wr_acked = 0; hb_cnt = 0; st_cnt = 0; dv_age = 0; extra_dv = 0;
                        if (MUT != 28) for (c = 0; c < 96; c = c + 1) acc[c] = 0;
                        prog_q <= 1'b1;
                    end
                end else if (st != S_FLT) begin
                    if (MUT == 52) begin
                        st <= S_RUN; next_req = 0; exp_req = 0; exp_beat = 0; total_beats = 0; outst = 0; tmo = 0;
                    end else if (MUT != 23) begin
                        fault_now = 1'b1; fcode = 8'h0B;
                    end
                end
            end
            if (busy_delay > 0) begin
                busy_delay = busy_delay - 1;
                if (busy_delay == 0) busy_q <= 1'b1;
            end
            // ---------------------------------------------------------------- stray completion / error
            if (wr_done && st != S_WR && st != S_FLT && st != S_IDLE && MUT != 35) begin
                fault_now = 1'b1; fcode = 8'h0B;
            end
            if (wr_done && st == S_IDLE && MUT != 35 && !nc_start) begin
                fault_now = 1'b1; fcode = 8'h0B;
            end
            if (MUT == 39 && !rd_valid && rd_error && st == S_RUN) begin
                fault_now = 1'b1; fcode = 8'h07;
            end
            // ---------------------------------------------------------------- read beats outside RUN
            rdr_q <= (st != S_IDLE && st != S_FLT) ? (lfsr[3] | lfsr[7]) : 1'b0;
            if (rd_valid && rd_ready && (st == S_PROC || st == S_WR || st == S_DONE)) begin
                fault_now = 1'b1; fcode = 8'h0B;                    // beat without an outstanding request
            end
            // ---------------------------------------------------------------- RUN
            if (st == S_RUN || (MUT == 40 && st == S_FLT)) begin
                if (rqv_q && rq_ready) begin
                    rqv_q <= 1'b0; next_req = next_req + 1; outst = outst + 1; ev = 1'b1;
                end else if (rqv_q && !rq_ready && MUT == 31) begin
                    rqv_q <= 1'b0;
                end else if (!rqv_q && next_req < NREQ && outst < 2 && !(MUT == 40 && st == S_FLT && next_req >= NREQ)) begin
                    rqv_q <= 1'b1;
                    off = 32'd512 * next_req;
                    if (MUT == 42) rqa_q <= {src_q[31:12], src_q[11:0] + off[11:0]};
                    else if (MUT == 43) rqa_q <= {1'b0, (src_q[30:0] + off[30:0])};
                    else rqa_q <= src_q + off;
                    rqb_q <= req_beats_of(next_req);
                end
                if (rd_valid && rd_ready) begin
                    if (MUT != 55) ev = 1'b1; else ev = 1'b0;
                    prog_q <= 1'b1;
                    total_beats = total_beats + 1;
                    if (outst == 0 && st == S_RUN) begin
                        fault_now = 1'b1; fcode = 8'h0B;
                    end else begin
                        neg_seen = 1'b0;
                        for (j = 0; j < ((MUT == 58) ? 16 : 32); j = j + 1) if (rd_data[8*j + 7]) neg_seen = 1'b1;
                        if (MUT == 59 && total_beats == 108) neg_seen = 1'b0;
                        if (MUT == 62 && neg_seen && MUT != 13) begin
                            fault_now = 1'b1; fcode = 8'h09;                  // data check ahead of the DMA error
                        end else if (rd_error && MUT != 37 && !(MUT == 61 && rd_last)) begin
                            fault_now = 1'b1; fcode = (MUT == 12) ? 8'h09 : 8'h07;
                        end else if (MUT != 34 && rd_last != (exp_beat == req_beats_of(exp_req) - 1)) begin
                            fault_now = 1'b1; fcode = 8'h0B;
                        end
                        if (neg_seen && MUT != 13 && !fault_now) begin
                            fault_now = 1'b1; fcode = 8'h09;
                        end
                        if (total_beats <= 108) begin
                            for (j = 0; j < 32; j = j + 1) tens[32 * (total_beats - 1) + j] = rd_data[8*j +: 8];
                        end
                        if (exp_beat == req_beats_of(exp_req) - 1) begin
                            exp_req = exp_req + 1; exp_beat = 0; outst = outst - 1;
                        end else exp_beat = exp_beat + 1;
                    end
                end
                if (st == S_RUN) begin
                    tmo = tmo + 1;
                    if (ev) tmo = 0;
                    if (MUT == 17) begin
                        hb_cnt = hb_cnt + 1;
                        if (hb_cnt >= 64) begin hb_cnt = 0; prog_q <= 1'b1; end
                    end
                    if (tmo >= TO && MUT != 16) begin
                        fault_now = 1'b1; fcode = (MUT == 54) ? 8'h09 : 8'h07;
                    end
                    if (total_beats >= TOTAL && !fault_now) begin
                        st <= S_PROC; st_cnt = 0; rdr_q <= 1'b0;
                    end
                end
            end
            // ---------------------------------------------------------------- PROC
            if (st == S_PROC) begin
                st_cnt = st_cnt + 1;
                if (st_cnt % 12 == 0) prog_q <= 1'b1;
                if (st_cnt >= 8 * 12) begin
                    for (c = 0; c < 96; c = c + 1) begin
                        sum = 0;
                        for (j = 0; j < 36; j = j + 1) begin
                            bsel = 36 * c + j;
                            if (MUT == 2) bsel = (bsel + 1) % 3456;
                            sum = sum + ((MUT == 47) ? (tens[bsel] & 8'hBF) : tens[bsel]);
                        end
                        if (MUT == 28) begin acc[c] = acc[c] + sum; sum = acc[c]; end
                        if (MUT == 60) res[c] = ((sum & 4095) + 18) / 36;
                        else if (MUT == 1) res[c] = sum / 36;
                        else res[c] = (sum + 18) / 36;
                        if (MUT == 49 && c >= 84) res[c] = 8'h00;
                    end
                    st <= S_WR; wr_issued = 0; wr_acked = 0; wr_outst = 0; tmo = 0; wqv_q <= 1'b0;
                end
            end
            // ---------------------------------------------------------------- WR
            if (st == S_WR) begin
                if (wqv_q && wq_ready) begin
                    wqv_q <= 1'b0; wr_issued = wr_issued + 1; wr_outst = wr_outst + 1; ev = 1'b1;
                    if (MUT != 33) prog_q <= 1'b1;
                end else if (wqv_q && !wq_ready && MUT == 29) begin
                    wqd_q <= wqd_q ^ 256'd1;
                end else if (!wqv_q && wr_issued < NW && wr_outst < MAX_WR_OUT) begin
                    wqv_q <= 1'b1;
                    if (MUT == 5) wqa_q <= dst_q + 32'd32 * (wr_issued + 1);
                    else if (MUT == 51) wqa_q <= {dst_q[31:12], dst_q[11:0] + 12'd32 * wr_issued[11:0]};
                    else wqa_q <= dst_q + 32'd32 * wr_issued;
                    for (j = 0; j < 32; j = j + 1) tmpbeat[8*j +: 8] = res[32 * wr_issued + j];
                    wqd_q <= tmpbeat;
                end
                if (wr_err && (wr_outst > 0 || wqv_q || wr_done) && MUT != 36) begin
                    fault_now = 1'b1; fcode = 8'h07;
                end
                if (wr_done) begin
                    if (wr_outst == 0) begin
                        if (MUT != 35) begin fault_now = 1'b1; fcode = 8'h0B; end
                    end else begin
                        wr_outst = wr_outst - 1; wr_acked = wr_acked + 1; ev = 1'b1;
                    end
                end
                tmo = tmo + 1;
                if (ev) tmo = 0;
                if (tmo >= TO && !fault_now) begin
                    fault_now = 1'b1; fcode = 8'h07;
                end
                if (MUT == 17) begin
                    hb_cnt = hb_cnt + 1;
                    if (hb_cnt >= 64) begin hb_cnt = 0; prog_q <= 1'b1; end
                end
                if (!fault_now && ((MUT == 8) ? (wr_acked >= 2) : (MUT == 50) ? (wr_acked >= 1) : (wr_acked >= NW))) begin
                    st <= S_DONE; dv_q <= 1'b1; dv_age = 0; wqv_q <= 1'b0;
                    if (MUT == 9) busy_q <= 1'b0;
                end
            end
            // ---------------------------------------------------------------- DONE
            if (st == S_DONE) begin
                dv_age = dv_age + 1;
                if (wr_err && dv_age <= 2 && MUT != 64) begin
                    fault_now = 1'b1; fcode = 8'h07;                // error reported one cycle after the last completion
                end
                if (nc_done_ready && dv_q) begin
                    dv_q <= 1'b0; busy_q <= 1'b0; st <= S_IDLE; prog_q <= 1'b1;
                    if (MUT == 11) extra_dv = 1;
                end else if (MUT == 10 && dv_age >= 4) begin
                    dv_q <= 1'b0;
                end
            end
            if (st == S_IDLE && extra_dv == 1) begin
                dv_q <= 1'b1; extra_dv = 2;
            end else if (st == S_IDLE && extra_dv == 2) begin
                dv_q <= 1'b0; extra_dv = 0;
            end
            // ---------------------------------------------------------------- fault capture
            if (fault_now && !flt_q) begin
                flt_q <= 1'b1; code_q <= fcode; st <= S_FLT; busy_q <= 1'b1; dv_q <= 1'b0;
                rqv_q <= (MUT == 40) ? rqv_q : 1'b0; wqv_q <= 1'b0; rdr_q <= 1'b0; flt_age = 0;
            end
            if (flt_q) begin
                flt_age = flt_age + 1;
                if (MUT == 20 && flt_age >= 3) begin flt_q <= 1'b0; st <= S_IDLE; busy_q <= 1'b0; end
                if (MUT == 21 && flt_age >= 10) code_q <= 8'h0B;
            end
        end
    end
endmodule
