// tb_p10_head_writer.v - INDEPENDENT testbench of eits_p10_head_writer (RTL Plan P8-05b / P12-06, Verification Plan
// VM-13, contract S3.5 / S2.2 / S2.6 / S1.4, Spec D.8 head record v2 / CR-P0-09; BLOCK TW, work package WP3).
// Written from the Phase-12 contract, the Spec and the Python reference Verification/oracle/p10_tw_ref.py only; the DUT
// source (beyond its port list) and the author's testbench/tools were not read.
//
// Environment: the DUT alone (descriptor + payload stream in, W1 ring writes out), an own ring model
// (p10_tw_ddr_model.v: random ready, random ack latency, in-order done pulses, byte-enable memory with visibility at the
// ack) and a firmware model (ring consumer): at every commit pulse it checks the record in the ring against the expected
// record of the Python reference, then ACKs 32 + padded length after a (random) delay.  Expected records (header incl.
// CRC-32 of the padded payload, padded payload) come only from the reference (+VECDIR/hw_*.hex).
//
// Verdict: 'TB_P10_HEAD_WRITER: PASS checks=N errors=0' / 'TB_P10_HEAD_WRITER: FAIL checks=N errors=M' (+ $fatal).
// plusargs: +VECDIR=<dir> (alias +HEXDIR; REQUIRED), +MODE=real|dir|rand (default real), +SEED=n, +PASSES=n (real: sends
//           the record list n times, wraps the ring), +PROFILE=0 ideal | 1 random stalls | 2 heavy stalls | 3 long ack latency 100..220 (default 1),
//           +QUICK, +STOPFAIL, +VERBOSE
// parameters: RING_SIZE (DUT parameter, power of two >= 8192), RING_BASE, DMA_TO (DUT DMA_TIMEOUT), MAXOUT
//
// CONTRACT REQUIREMENT -> CHECK (coverage map)
//  S3.5/D.8 record = 32 B head {magic, version 2, model, dtype 1, flags, frame_id, node, group, C/H/W, byte_len,
//           tile_y, tile_x, crc32}; payload padded with zeros to 32 B; CRC-32 over the PADDED payload   commit-time compare
//           of the ring bytes with the reference record (every record, every mode)
//  S3.5 payload written FIRST at wr_ptr+32 (mod RING_SIZE, bursts split at the ring end), head beat at wr_ptr only
//           after all payload requests were acked; commit after the head ack                            beat monitor
//           (classification by address, head last, all earlier requests acked at the head beat), commit-time
//           visibility (ring memory is updated at the ack), exactly-once payload beats
//  S3.5 ACK = 32 + padded length; wr_ptr advances by 32 + padded length at the commit; rd_ptr by ACKs; free_bytes
//           = RING_SIZE - (wr_ptr - rd_ptr); counters are monotonic (full distinguishable from empty)  pointer monitor
//           (settled windows), scen_exact_fill (the ring is filled exactly, free_bytes 0, wr_ptr - rd_ptr = RING_SIZE)
//  S3.5 ring wrap: head in the last 32 B, payload wrapping, payload straddling the ring end             scen_wrap (goto_offset
//           places the write position at every beat offset of the last 13 beats and at 0)
//  S3.5 space rule: needs 32 + padded bytes free, else WAIT (no fault, backpressure); 0x08 only after wd_limit cycles
//           without ACK (counted from the later of the last ACK and the start of the wait); heartbeat progress pulse
//           every 64 cycles during the wait; CSR watchdog (0x04) must not pre-empt                      scen_full_wait (late ACK,
//           partial ACKs restart the count), scen_full_no_ack (also with an old ACK), csr-watchdog model, spacing check
//  S3.5 invalid length (0 or > 6,144) -> 0x08                                                            scen_badlen
//  S3/S2.2 faults: wr_err -> 0x07 (with and without a done pulse, first / middle / head request),
//           no ack for DMA_TIMEOUT -> 0x07 before the CSR watchdog; fault sticky, first code held         scen_w1_faults
//  S1.4 engine_progress: one pulse per unit of real work, NO synthetic pulses (except the ring-full heartbeat)  idle rules
//  S3 common: only control state reset: reset sweep (reset at every cycle offset of a record, then the next record is
//           clean and the pointers restart at 0)                                                           scen_reset
//  S3.5 CRC-32 (parallel, >= 1 beat/cycle): payload stream accepted without bubbles (ideal profile)       scen_perf
// NOT covered (reason): area/timing (synthesis), ACK larger than the outstanding bytes (the contract defines no
//  behaviour), descriptors queued while another record is in flight (the interface hands one record at a time and
//  the contract fixes no queue depth), garbage in head_flags[7:2] (producer rule: bits 7:2 = 0), non-multiple-of-4
//  byte_len (S32 elements only), payload beats beyond ceil(byte_len/32).
`timescale 1ns/1ps
`ifndef DUT_MODULE
`define DUT_MODULE eits_p10_head_writer
`endif
`define CHK(cond, args) begin checks = checks + 1; if (!(cond)) begin errors = errors + 1; if (errors <= 60 || verbose != 0) $display args; if (stopfail != 0) begin $display("TB_P10_HEAD_WRITER: FAIL (stopfail) checks=%0d errors=%0d", checks, errors); $fatal(1, "stopfail"); end end end

module tb_p10_head_writer;
    parameter [31:0]  RING_SIZE = 32'h0010_0000;
    parameter [31:0]  RING_BASE = 32'h1030_0000;
    parameter integer DMA_TO    = 1024;
    parameter integer MAXOUT    = 32;
    parameter integer TOTAL_CYC = 120000000;
    localparam integer RB       = RING_SIZE / 32;

    // ------------------------------------------------------------------ signals
    reg         clk = 1'b0;
    reg         rst_n = 1'b0;
    always #5 clk = ~clk;

    reg  [31:0] ring_base_r;
    reg         ack_valid;
    reg  [31:0] ack_len;
    wire [31:0] wr_ptr, rd_ptr, free_bytes;
    reg  [31:0] wd_limit;
    reg         head_valid;
    wire        head_ready;
    reg  [7:0]  head_model;
    reg  [15:0] head_frame_id;
    reg  [7:0]  head_node_id;
    reg  [7:0]  head_group;
    reg  [7:0]  head_flags;
    reg  [15:0] head_c, head_h, head_w, head_tile_y, head_tile_x;
    reg  [31:0] head_byte_len;
    reg         tile_valid;
    wire        tile_ready;
    reg  [255:0] tile_data;
    reg         tile_last;
    wire        wq_valid, wq_ready, wq_last, wr_done, wr_err;
    wire [31:0] wq_addr, wq_mask;
    wire [255:0] wq_data;
    wire        commit_valid;
    wire [31:0] commit_addr, commit_len;
    wire        fault, progress, busy;
    wire [7:0]  fault_code;

    integer checks, errors, verbose, stopfail;
    integer cyc;
    reg [31:0] rs;
    function [31:0] rnd32(input integer dummy);
        begin
            rs = rs ^ (rs << 13);
            rs = rs ^ (rs >> 17);
            rs = rs ^ (rs << 5);
            rnd32 = rs;
        end
    endfunction
    function integer rndr(input integer lo, input integer hi);   // inclusive
        begin
            if (hi <= lo) rndr = lo;
            else rndr = lo + (rnd32(0) % (hi - lo + 1));
        end
    endfunction

    // ------------------------------------------------------------------ DUT and ring model
    `DUT_MODULE #(.RING_SIZE(RING_SIZE), .DMA_TIMEOUT(DMA_TO), .MAX_OUT(MAXOUT)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .ring_base(ring_base_r), .ack_valid(ack_valid), .ack_len(ack_len),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes), .wd_limit(wd_limit),
        .head_valid(head_valid), .head_ready(head_ready), .head_model(head_model), .head_frame_id(head_frame_id),
        .head_node_id(head_node_id), .head_group(head_group), .head_flags(head_flags), .head_c(head_c),
        .head_h(head_h), .head_w(head_w), .head_tile_y(head_tile_y), .head_tile_x(head_tile_x),
        .head_byte_len(head_byte_len),
        .tile_valid(tile_valid), .tile_ready(tile_ready), .tile_data(tile_data), .tile_last(tile_last),
        .wq_valid(wq_valid), .wq_ready(wq_ready), .wq_addr(wq_addr), .wq_data(wq_data), .wq_mask(wq_mask),
        .wq_last(wq_last), .wr_done(wr_done), .wr_err(wr_err),
        .commit_valid(commit_valid), .commit_addr(commit_addr), .commit_len(commit_len),
        .fault(fault), .fault_code(fault_code), .progress(progress), .busy(busy));

    p10_tw_ddr_model #(.MEM_BASE(RING_BASE), .MEM_BEATS(RB), .MAXOUT(MAXOUT), .TRACK(0), .SEED(32'h5EED0001), .NAME("W1")) u_ring (
        .clk(clk), .rst_n(rst_n), .wq_valid(wq_valid), .wq_ready(wq_ready), .wq_addr(wq_addr), .wq_data(wq_data),
        .wq_mask(wq_mask), .wq_last(wq_last), .dut_fault(fault), .wr_done(wr_done), .wr_err(wr_err));

    // ------------------------------------------------------------------ vectors
    reg [255:0] hcmd [0:4095];
    reg [255:0] hpay [0:131071];
    reg [255:0] hexp [0:131071];
    integer nrec;
    reg [8*256-1:0] vecdir;
    reg [8*300-1:0] fname;

    function [7:0]  rf_model (input integer r); rf_model = hcmd[r][7:0]; endfunction
    function [15:0] rf_frame (input integer r); rf_frame = hcmd[r][23:8]; endfunction
    function [7:0]  rf_node  (input integer r); rf_node  = hcmd[r][31:24]; endfunction
    function [7:0]  rf_group (input integer r); rf_group = hcmd[r][39:32]; endfunction
    function [7:0]  rf_flags (input integer r); rf_flags = hcmd[r][47:40]; endfunction
    function [15:0] rf_c     (input integer r); rf_c     = hcmd[r][63:48]; endfunction
    function [15:0] rf_h     (input integer r); rf_h     = hcmd[r][79:64]; endfunction
    function [15:0] rf_w     (input integer r); rf_w     = hcmd[r][95:80]; endfunction
    function [15:0] rf_ty    (input integer r); rf_ty    = hcmd[r][111:96]; endfunction
    function [15:0] rf_tx    (input integer r); rf_tx    = hcmd[r][127:112]; endfunction
    function [31:0] rf_len   (input integer r); rf_len   = hcmd[r][159:128]; endfunction
    function integer rf_nb   (input integer r); rf_nb    = hcmd[r][175:160]; endfunction
    function integer rf_poff (input integer r); rf_poff  = hcmd[r][207:176]; endfunction
    function integer rf_eoff (input integer r); rf_eoff  = hcmd[r][239:208]; endfunction
    function integer rf_total(input integer r); rf_total = 32 + 32 * rf_nb(r); endfunction   // 32 + padded payload

    task load_vec;
        begin
            $sformat(fname, "%0s/hw_cmds.hex", vecdir); $readmemh(fname, hcmd);
            $sformat(fname, "%0s/hw_pay.hex",  vecdir); $readmemh(fname, hpay);
            $sformat(fname, "%0s/hw_exp.hex",  vecdir); $readmemh(fname, hexp);
            nrec = 0;
            while (nrec < 4096 && hcmd[nrec][255:248] === 8'hA5) nrec = nrec + 1;
        end
    endtask

    // ------------------------------------------------------------------ state shared by monitor and scenarios
    integer fw_wr, fw_rd;                 // expected wr_ptr / rd_ptr (committed / acked bytes)
    integer k_ack_mode;                   // 0 automatic ACK after k_ack_dmin..dmax, 1 no automatic ACK
    integer k_ack_dmin, k_ack_dmax;
    integer ackq_due [0:1023];
    integer ackq_len [0:1023];
    integer ackq_wr, ackq_rd;
    integer last_ack_cyc;
    integer commits;                      // commit pulses seen since reset
    integer rec_q [0:255];                // records accepted (descriptor handshake) and not yet committed
    integer rq_h, rq_t;
    integer cur_wr;                       // fw_wr when the queue head record started
    reg [255:0] seen_vec;
    integer pay_cnt;
    reg     head_seen;
    integer req_acc, acked;               // requests accepted on W1 / done pulses seen (monitor accounting)
    integer req_before_head;
    integer p_cur_rec;
    reg     p_offering;                   // the producer has a descriptor presented / waiting
    reg     abort_prod, prod_busy;
    integer recs_committed, recs_offered, recs_accepted;
    integer tile_hs, tile_hs_rec, tile_first_cyc, tile_last_cyc;
    integer desc_acc_cyc;
    reg     exp_fault;
    integer fault_cyc;
    reg     fault_seen;
    reg [7:0] fault_code_first;
    integer progress_cnt;
    integer prog_t [0:4095];
    integer wd_cnt;
    reg     csr_wd_fired;
    reg     idle_chk_en;
    integer last_real_cyc;
    integer last_commit_cyc_p, last_ack_cyc_p;
    reg     commit_window;
    integer cmp_bad_beat;

    task queue_ack(input integer len, input integer delay);
        begin
            ackq_due[ackq_wr % 1024] = cyc + delay;
            ackq_len[ackq_wr % 1024] = len;
            ackq_wr = ackq_wr + 1;
        end
    endtask

    always @(negedge clk) begin
        ack_valid = 1'b0;
        ack_len   = rnd32(0);              // junk while no ACK
        if (rst_n && ackq_rd != ackq_wr && ackq_due[ackq_rd % 1024] <= cyc) begin
            ack_valid = 1'b1;
            ack_len   = ackq_len[ackq_rd % 1024];
            ackq_rd   = ackq_rd + 1;
        end
    end

    task ring_poison;
        integer q;
        begin
            for (q = 0; q < RB; q = q + 1) u_ring.mem[q] = {8{32'hDEAD0000 ^ q[31:0]}};
        end
    endtask

    // compare the ring bytes of a committed record with the expected record
    task compare_record(input integer r, input integer wrcnt);
        integer k, nb, ridx, eoff;
        reg [255:0] got, exp;
        begin
            nb = 1 + rf_nb(r);
            eoff = rf_eoff(r);
            cmp_bad_beat = -1;
            for (k = 0; k < nb; k = k + 1) begin
                ridx = (((wrcnt % RING_SIZE) / 32) + k) % RB;
                got  = u_ring.mem[ridx];
                exp  = hexp[eoff + k];
                if (got !== exp && cmp_bad_beat < 0) begin
                    cmp_bad_beat = k;
                    $display("HW: record %0d beat %0d (ring beat %0d): got %h exp %h", r, k, ridx, got, exp);
                end
            end
        end
    endtask

    // ------------------------------------------------------------------ the monitor
    integer  rr, nbp, k_idx;
    integer  trace_from, trace_to;
    reg [31:0] exp_head_addr, dlt;
    always @(posedge clk) begin
        cyc = cyc + 1;
        if (cyc >= trace_from && cyc <= trace_to)
            $display("TR %0d: hv=%b hr=%b tv=%b tr=%b tl=%b | wqv=%b wqr=%b a=%h m=%h l=%b | done=%b err=%b | ack=%b %0d | commit=%b | fault=%b %02h prog=%b busy=%b wr=%0d rd=%0d free=%0d",
                     cyc, head_valid, head_ready, tile_valid, tile_ready, tile_last, wq_valid, wq_ready, wq_addr, wq_mask, wq_last, wr_done, wr_err,
                     ack_valid, ack_len, commit_valid, fault, fault_code, progress, busy, wr_ptr, rd_ptr, free_bytes);
        if (cyc > TOTAL_CYC) begin
            $display("TB_P10_HEAD_WRITER: FAIL (global cycle limit) checks=%0d errors=%0d", checks, errors);
            $fatal(1, "limit");
        end
        if (rst_n) begin
            `CHK((^{head_ready, tile_ready, wq_valid, commit_valid, fault, progress, busy}) !== 1'bx,
                 ("HW: X on a control output t=%0t (head_ready=%b tile_ready=%b wq_valid=%b commit=%b fault=%b prog=%b busy=%b)",
                  $time, head_ready, tile_ready, wq_valid, commit_valid, fault, progress, busy))
            if (wr_done === 1'b1) acked = acked + 1;           // a done pulse of this cycle counts as seen
            if (ack_valid === 1'b1) begin
                fw_rd = fw_rd + ack_len;
                last_ack_cyc = cyc;
                last_ack_cyc_p = cyc;
                last_real_cyc = cyc;
            end
            // ---- descriptor handshake
            if (head_valid && head_ready === 1'b1) begin
                rec_q[rq_t % 256] = p_cur_rec;
                rq_t = rq_t + 1;
                recs_accepted = recs_accepted + 1;
                desc_acc_cyc = cyc;
                last_real_cyc = cyc;
                if (rq_t - rq_h == 1) begin
                    pay_cnt = 0; head_seen = 0; seen_vec = 256'h0; cur_wr = fw_wr; commit_window = 0;
                end
            end
            // ---- tile stream handshake
            if (tile_valid && tile_ready === 1'b1) begin
                tile_hs = tile_hs + 1;
                tile_hs_rec = tile_hs_rec + 1;
                if (tile_hs == 1) tile_first_cyc = cyc;
                tile_last_cyc = cyc;
                last_real_cyc = cyc;
                `CHK(rq_t != rq_h, ("HW: payload beat accepted with no record accepted t=%0t", $time))
            end
            // ---- W1 request accepted
            if (wq_valid === 1'b1 && wq_ready === 1'b1) begin
                last_real_cyc = cyc;
                if (rq_t == rq_h) begin
                    `CHK(0, ("HW: ring write with no record in flight t=%0t addr=%h", $time, wq_addr))
                end else begin
                    rr = rec_q[rq_h % 256];
                    nbp = rf_nb(rr);
                    exp_head_addr = RING_BASE + (cur_wr % RING_SIZE);
                    `CHK(wq_mask === 32'hFFFF_FFFF, ("HW: W1 mask not all ones: %h t=%0t", wq_mask, $time))
                    if (wq_addr === exp_head_addr) begin
                        `CHK(!head_seen, ("HW: head beat written twice t=%0t", $time))
                        `CHK(pay_cnt == nbp, ("HW: head beat before all payload beats (%0d of %0d) t=%0t", pay_cnt, nbp, $time))
                        `CHK(acked == req_acc, ("HW: head beat with %0d payload request(s) not yet acked t=%0t", req_acc - acked, $time))
                        head_seen = 1;
                        req_before_head = req_acc;
                    end else begin
                        dlt = (wq_addr - RING_BASE) - ((cur_wr + 32) % RING_SIZE);
                        dlt = (dlt + RING_SIZE) % RING_SIZE;
                        k_idx = dlt / 32;
                        `CHK(dlt[4:0] == 5'd0 && k_idx < nbp, ("HW: ring write outside the record (addr=%h, head %h, payload %0d beats from %h) t=%0t",
                              wq_addr, exp_head_addr, nbp, RING_BASE + ((cur_wr + 32) % RING_SIZE), $time))
                        if (k_idx < nbp) begin
                            `CHK(!seen_vec[k_idx], ("HW: payload beat %0d written twice t=%0t", k_idx, $time))
                            seen_vec[k_idx] = 1'b1;
                            pay_cnt = pay_cnt + 1;
                            `CHK(!head_seen, ("HW: payload beat after the head beat t=%0t", $time))
                        end
                    end
                    if (wq_last === 1'b1) req_acc = req_acc + 1;
                end
            end
            // pointers may move from the head ack on
            if (head_seen && acked > req_before_head) commit_window = 1;
            // ---- commit
            if (commit_valid === 1'b1) begin
                commits = commits + 1;
                last_real_cyc = cyc;
                last_commit_cyc_p = cyc;
                if (rq_t == rq_h) begin
                    `CHK(0, ("HW: commit with no record in flight t=%0t", $time))
                end else begin
                    rr = rec_q[rq_h % 256];
                    `CHK(head_seen && pay_cnt == rf_nb(rr), ("HW: commit before the record was written (head_seen=%0d, payload %0d of %0d) t=%0t",
                          head_seen, pay_cnt, rf_nb(rr), $time))
                    `CHK(acked >= req_before_head + 1, ("HW: commit before the head beat was acknowledged (acked %0d, head was request %0d) t=%0t",
                          acked, req_before_head + 1, $time))
                    `CHK(commit_addr === RING_BASE + (cur_wr % RING_SIZE), ("HW: commit_addr %h expected %h (wr counter %0d) t=%0t",
                          commit_addr, RING_BASE + (cur_wr % RING_SIZE), cur_wr, $time))
                    `CHK(commit_len === rf_total(rr), ("HW: commit_len %0d expected %0d (byte_len %0d) t=%0t",
                          commit_len, rf_total(rr), rf_len(rr), $time))
                    `CHK(tile_hs_rec >= rf_nb(rr), ("HW: commit before all payload beats were consumed (%0d of %0d) t=%0t", tile_hs_rec, rf_nb(rr), $time))
                    compare_record(rr, cur_wr);
                    `CHK(cmp_bad_beat < 0, ("HW: ring contents of record %0d differ from the reference (first bad beat %0d, wr counter %0d) t=%0t",
                          rr, cmp_bad_beat, cur_wr, $time))
                    fw_wr = fw_wr + rf_total(rr);
                    rq_h = rq_h + 1;
                    recs_committed = recs_committed + 1;
                    tile_hs_rec = tile_hs_rec - rf_nb(rr);
                    pay_cnt = 0; head_seen = 0; seen_vec = 256'h0; cur_wr = fw_wr; commit_window = 0;
                    if (k_ack_mode == 0) queue_ack(rf_total(rr), rndr(k_ack_dmin, k_ack_dmax));
                end
            end
            // ---- pointers (settled windows only)
            if (cyc - last_commit_cyc_p >= 3 && cyc - last_ack_cyc_p >= 3 && !commit_window) begin
                `CHK(wr_ptr === fw_wr, ("HW: wr_ptr %0d expected %0d t=%0t", wr_ptr, fw_wr, $time))
                `CHK(rd_ptr === fw_rd, ("HW: rd_ptr %0d expected %0d t=%0t", rd_ptr, fw_rd, $time))
                `CHK(free_bytes === (RING_SIZE - (fw_wr - fw_rd)), ("HW: free_bytes %0d expected %0d (wr %0d rd %0d) t=%0t",
                      free_bytes, RING_SIZE - (fw_wr - fw_rd), fw_wr, fw_rd, $time))
            end
            // ---- fault
            if (fault === 1'b1) begin
                if (!fault_seen) begin
                    fault_seen = 1; fault_cyc = cyc; fault_code_first = fault_code;
                    `CHK(exp_fault, ("HW: unexpected FAULT code 0x%02h t=%0t (cyc %0d: wr_ptr %0d rd_ptr %0d free %0d, model wr %0d rd %0d, in flight %0d, acks pending %0d, last ack %0d cycles ago, wd_limit %0d, record %0d byte_len %0d, tile beats %0d)",
                          fault_code, $time, cyc, wr_ptr, rd_ptr, free_bytes, fw_wr, fw_rd, rq_t - rq_h, ackq_wr - ackq_rd, cyc - last_ack_cyc, wd_limit,
                          (rq_t != rq_h) ? rec_q[rq_h % 256] : -1, (rq_t != rq_h) ? rf_len(rec_q[rq_h % 256]) : 0, tile_hs_rec))
                end else begin
                    `CHK(fault_code === fault_code_first, ("HW: fault_code changed %02h -> %02h after the first fault t=%0t",
                          fault_code_first, fault_code, $time))
                end
            end else if (fault_seen) begin
                `CHK(0, ("HW: fault dropped without a reset t=%0t", $time))
                fault_seen = 0;
            end
            // ---- progress / CSR watchdog model (no progress pulse for wd_limit cycles while a record is pending)
            if (progress === 1'b1) begin
                progress_cnt = progress_cnt + 1;
                if (progress_cnt < 4096) prog_t[progress_cnt] = cyc;
                wd_cnt = 0;
            end else if ((rq_t != rq_h || p_offering) && !fault_seen) begin
                wd_cnt = wd_cnt + 1;
            end
            if (!fault_seen && wd_limit >= 64 && wd_cnt >= wd_limit && !csr_wd_fired) begin
                csr_wd_fired = 1;
                `CHK(0, ("HW: CSR watchdog (0x04) would fire: no progress pulse for %0d cycles t=%0t", wd_cnt, $time))
            end
            // ---- idle rules: nothing happens without work, no synthetic progress, busy low
            if (idle_chk_en && rq_t == rq_h && !p_offering && acked == req_acc && ackq_rd == ackq_wr && !fault_seen) begin
                if (cyc - last_real_cyc > 4) begin
                    `CHK(progress !== 1'b1, ("HW: synthetic progress pulse while idle t=%0t", $time))
                    `CHK(wq_valid !== 1'b1, ("HW: ring write while idle t=%0t", $time))
                    `CHK(busy === 1'b0, ("HW: busy while idle t=%0t", $time))
                end
            end
            if (rq_t != rq_h && !fault_seen && cyc - desc_acc_cyc >= 2)
                `CHK(busy === 1'b1 || commit_valid === 1'b1, ("HW: busy low while a record is in flight t=%0t", $time))
        end
    end

    // ------------------------------------------------------------------ producer tasks
    task scramble_desc;
        begin
            head_model = rnd32(0); head_frame_id = rnd32(0); head_node_id = rnd32(0); head_group = rnd32(0);
            head_flags = rnd32(0) & 8'h03; head_c = rnd32(0); head_h = rnd32(0); head_w = rnd32(0);
            head_tile_y = rnd32(0); head_tile_x = rnd32(0); head_byte_len = rnd32(0);
        end
    endtask

    task scramble_tile;
        begin
            tile_data = {rnd32(0), rnd32(0), rnd32(0), rnd32(0), rnd32(0), rnd32(0), rnd32(0), rnd32(0)};
            tile_last = rnd32(0);
        end
    endtask

    reg ok_desc, ok_pay;
    // present the descriptor of record r (length overridable) and wait for head_ready
    task send_desc_raw(input integer r, input [31:0] blen, input integer tmo);
        integer t0;
        reg hs;
        begin
            @(negedge clk);
            ok_desc = 1;
            if (abort_prod) ok_desc = 0;
            else begin
                head_valid = 1'b1; head_model = rf_model(r); head_frame_id = rf_frame(r); head_node_id = rf_node(r);
                head_group = rf_group(r); head_flags = rf_flags(r); head_c = rf_c(r); head_h = rf_h(r); head_w = rf_w(r);
                head_tile_y = rf_ty(r); head_tile_x = rf_tx(r); head_byte_len = blen;
                p_cur_rec = r; p_offering = 1'b1; recs_offered = recs_offered + 1;
                t0 = cyc; hs = 0;
                while (!hs && ok_desc) begin
                    @(posedge clk);
                    if (head_ready === 1'b1) hs = 1;
                    else if (cyc - t0 > tmo || abort_prod) ok_desc = 0;
                end
                @(negedge clk);
                head_valid = 1'b0; scramble_desc; p_offering = 1'b0;
            end
        end
    endtask

    task send_desc(input integer r, input integer tmo);
        begin
            send_desc_raw(r, rf_len(r), tmo);
        end
    endtask

    // stream the payload beats of record r; gap_pct: probability (0..100) of an idle cycle before a beat
    task send_payload(input integer r, input integer gap_pct, input integer tmo);
        integer k, nb, off, t0;
        reg hs;
        begin
            nb = rf_nb(r); off = rf_poff(r); ok_pay = 1;
            for (k = 0; k < nb && ok_pay; k = k + 1) begin
                @(negedge clk);
                tile_valid = 1'b0;                    // the previous beat was accepted at the last edge
                while (gap_pct > 0 && (rnd32(0) % 100) < gap_pct && !abort_prod) begin
                    tile_valid = 1'b0; scramble_tile; @(negedge clk);
                end
                if (abort_prod) ok_pay = 0;
                else begin
                    tile_valid = 1'b1; tile_data = hpay[off + k]; tile_last = (k == nb - 1);
                    t0 = cyc; hs = 0;
                    while (!hs && ok_pay) begin
                        @(posedge clk);
                        if (tile_ready === 1'b1) hs = 1;
                        else if (cyc - t0 > tmo || abort_prod) ok_pay = 0;
                    end
                end
            end
            @(negedge clk);
            tile_valid = 1'b0; scramble_tile;
        end
    endtask

    // one complete record: descriptor, then payload (mode 0) or both at once (mode 1)
    task send_record(input integer r, input integer mode, input integer gap_pct, input integer tmo);
        begin
            prod_busy = 1;
            if (mode == 0) begin
                send_desc(r, tmo);
                ok_pay = 0;
                if (ok_desc) send_payload(r, gap_pct, tmo);
            end else begin
                fork
                    send_desc(r, tmo);
                    send_payload(r, gap_pct, tmo);
                join
            end
            prod_busy = 0;
        end
    endtask

    task wait_idle(input integer tmo);
        integer t0;
        begin
            t0 = cyc;
            while ((rq_t != rq_h || ackq_rd != ackq_wr) && cyc - t0 < tmo) @(posedge clk);
            repeat (6) @(posedge clk);
        end
    endtask

    task stop_producer;
        begin
            abort_prod = 1;
            while (prod_busy) @(posedge clk);
            repeat (3) @(posedge clk);
            abort_prod = 0;
        end
    endtask

    task do_reset(input integer n);
        begin
            @(negedge clk);
            rst_n = 1'b0; head_valid = 1'b0; tile_valid = 1'b0; ack_valid = 1'b0;
            ackq_rd = ackq_wr;
            repeat (n) @(negedge clk);
            fw_wr = 0; fw_rd = 0; rq_h = 0; rq_t = 0; pay_cnt = 0; head_seen = 0; seen_vec = 256'h0; cur_wr = 0;
            req_acc = 0; acked = 0; req_before_head = 0; tile_hs_rec = 0; commits = 0; commit_window = 0;
            fault_seen = 0; exp_fault = 0; csr_wd_fired = 0; wd_cnt = 0; progress_cnt = 0; p_offering = 0;
            recs_committed = 0;
            last_commit_cyc_p = cyc + 4; last_ack_cyc_p = cyc + 4; last_real_cyc = cyc;
            rst_n = 1'b1;
            repeat (3) @(negedge clk);
        end
    endtask

    // ------------------------------------------------------------------ helper: write offset navigation
    integer tot_base;                     // index of the record with total 64 (directed set: 24)
    function integer rec_by_total(input integer total);
        begin
            rec_by_total = tot_base + (total - 64) / 32;
        end
    endfunction

    // send filler records (acked at once) until the ring write counter modulo RING_SIZE equals off
    task goto_offset(input integer off);
        integer gap, f, guard;
        begin
            guard = 0;
            gap = ((off - (fw_wr % RING_SIZE)) + RING_SIZE) % RING_SIZE;
            while (gap != 0 && guard < (RING_SIZE / 4096) + 16) begin
                if (gap >= 64 && gap <= 6176) f = gap;
                else if (gap == 32) f = 6176;
                else f = (gap - 64 > 6176) ? 6176 : gap - 64;
                send_record(rec_by_total(f), 0, 0, 40000);
                wait_idle(40000);
                gap = ((off - (fw_wr % RING_SIZE)) + RING_SIZE) % RING_SIZE;
                guard = guard + 1;
            end
        end
    endtask

    task set_profile(input integer p);
        begin
            case (p)
                0: begin
                    u_ring.k_rdy_pct = 256; u_ring.k_lat_min = 0; u_ring.k_lat_max = 0;
                    k_ack_dmin = 0; k_ack_dmax = 0;
                end
                1: begin
                    u_ring.k_rdy_pct = 170; u_ring.k_lat_min = 1; u_ring.k_lat_max = 12;
                    k_ack_dmin = 0; k_ack_dmax = 60;
                end
                2: begin
                    u_ring.k_rdy_pct = 60; u_ring.k_lat_min = 2; u_ring.k_lat_max = 40;
                    k_ack_dmin = 5; k_ack_dmax = 300;
                end
                default: begin     // 3: ring always ready, very long ack latency (the MAX_OUT limit binds)
                    u_ring.k_rdy_pct = 256; u_ring.k_lat_min = 100; u_ring.k_lat_max = 220;
                    k_ack_dmin = 0; k_ack_dmax = 40;
                end
            endcase
        end
    endtask

    // ------------------------------------------------------------------ scenarios
    integer s_passes, s_profile, quick;
    integer i, j, p, k;
    integer t_a, t_b;
    reg timer_stop;

    task phase_banner(input [8*40-1:0] name);
        begin
            if (verbose != 0) $display("HW: --- %0s (cyc %0d, checks %0d, errors %0d)", name, cyc, checks, errors);
        end
    endtask

    task scen_real;
        integer pass, mode, gp, stop_all;
        begin
            phase_banner("real");
            stop_all = 0;
            for (pass = 0; pass < s_passes && !stop_all; pass = pass + 1) begin
                for (i = 0; i < nrec && !stop_all; i = i + 1) begin
                    mode = (i % 7 == 3) ? 1 : 0;
                    gp = (s_profile == 0) ? 0 : (s_profile == 1 ? 15 : 45);
                    send_record(i, mode, gp, 60000);
                    `CHK(ok_desc && ok_pay, ("HW: real record %0d pass %0d not accepted/consumed in time (desc=%0d pay=%0d)", i, pass, ok_desc, ok_pay))
                    if (!(ok_desc && ok_pay)) stop_all = 1;
                end
                wait_idle(100000);
                `CHK(rq_t == rq_h, ("HW: records still in flight at the end of pass %0d", pass))
                `CHK(recs_committed == (pass + 1) * nrec, ("HW: committed %0d records after pass %0d, expected %0d", recs_committed, pass, (pass + 1) * nrec))
            end
        end
    endtask

    task scen_perf;
        integer nb, big;
        begin
            phase_banner("perf");
            set_profile(0); k_ack_mode = 0;
            ring_poison;
            big = -1;
            for (i = 0; i < nrec; i = i + 1) if (rf_nb(i) >= 100 && big < 0) big = i;
            if (big >= 0) begin
                tile_hs = 0; tile_first_cyc = 0; tile_last_cyc = 0;
                send_record(big, 0, 0, 40000);
                wait_idle(40000);
                nb = rf_nb(big);
                `CHK(tile_last_cyc - tile_first_cyc <= nb - 1 + 6, ("HW: payload of %0d beats took %0d cycles (>= 1 beat/cycle required, ideal ring)",
                      nb, tile_last_cyc - tile_first_cyc + 1))
                $display("HW: perf record of %0d payload beats: stream %0d cycles, descriptor->commit %0d cycles",
                         nb, tile_last_cyc - tile_first_cyc + 1, cyc - desc_acc_cyc);
            end
        end
    endtask

    // directed byte lengths in several orders (the ring wraps)
    task scen_sizes;
        integer n, mode;
        begin
            phase_banner("sizes");
            n = 24;
            for (p = 0; p < (quick ? 1 : 3); p = p + 1) begin
                for (i = 0; i < n; i = i + 1) begin
                    j = (p == 0) ? i : (p == 1 ? n - 1 - i : (i * 7 + 3) % n);
                    mode = (i + p) % 2;
                    send_record(j, mode, (s_profile == 0) ? 0 : 20, 60000);
                    `CHK(ok_desc && ok_pay, ("HW: sizes record %0d not accepted/consumed (desc=%0d pay=%0d)", j, ok_desc, ok_pay))
                end
                wait_idle(100000);
            end
        end
    endtask

    // exact fill with records of total 2048, no ACK; one more record must WAIT (no fault), then complete after one ACK
    task scen_exact_fill;
        integer q;
        begin
            phase_banner("exact_fill");
            do_reset(4);
            ring_poison;
            set_profile(s_profile); k_ack_mode = 1; wd_limit = 4096;
            q = RING_SIZE / 2048;
            for (i = 0; i < q; i = i + 1) begin
                send_record(rec_by_total(2048), 0, 0, 60000);
                `CHK(ok_desc && ok_pay, ("HW: exact-fill record %0d not accepted", i))
            end
            wait_idle(60000);
            `CHK(recs_committed == q, ("HW: exact fill committed %0d of %0d records", recs_committed, q))
            `CHK(fw_wr == RING_SIZE, ("HW: ring not exactly full (%0d)", fw_wr))
            repeat (8) @(posedge clk);
            `CHK(free_bytes === 32'd0, ("HW: free_bytes %0d with an exactly full ring", free_bytes))
            `CHK(wr_ptr - rd_ptr === RING_SIZE, ("HW: wr_ptr-rd_ptr %0d with a full ring (full must differ from empty)", wr_ptr - rd_ptr))
            fork
                send_record(rec_by_total(2048), 0, 0, 6000);
                begin
                    repeat (700) @(posedge clk);
                    `CHK(!fault_seen, ("HW: fault while waiting for ring space t=%0t", $time))
                    `CHK(commits == q, ("HW: record committed into a full ring"))
                    queue_ack(2048, 0);
                end
            join
            wait_idle(8000);
            `CHK(recs_committed == q + 1, ("HW: waiting record not completed after the ACK (%0d of %0d)", recs_committed, q + 1))
            `CHK(!fault_seen, ("HW: fault after the ACK freed the space"))
            k_ack_mode = 0;
            if (fw_wr - fw_rd > 0) queue_ack(fw_wr - fw_rd, 0);
            repeat (20) @(posedge clk);
        end
    endtask

    // ring full, ACKs arrive late but within wd_limit (partial: three ACKs, each insufficient or just enough)
    task scen_full_wait(input integer wdl, input integer late, input integer partial);
        integer q, t0, nwait, kk, spacing_ok, np;
        begin
            phase_banner("full_wait");
            do_reset(4);
            ring_poison;
            set_profile(0); k_ack_mode = 1;
            wd_limit = wdl;
            q = RING_SIZE / 2048;
            for (i = 0; i < q; i = i + 1) send_record(rec_by_total(2048), 0, 0, 60000);
            wait_idle(60000);
            repeat (4) @(posedge clk);
            progress_cnt = 0;
            t0 = cyc;
            fork
                send_record(rec_by_total(partial ? 4128 : 2048), 0, 0, wdl + 6000);
                begin
                    repeat (late) @(posedge clk);
                    if (partial) begin
                        queue_ack(2048, 0);
                        repeat (late / 2) @(posedge clk);
                        queue_ack(2048, 0);
                        repeat (late / 2) @(posedge clk);
                        queue_ack(2048, 0);
                    end else queue_ack(2048, 0);
                end
            join
            nwait = cyc - t0;
            wait_idle(wdl + 6000);
            `CHK(!fault_seen, ("HW: fault with the ACK %0d cycles into a wait (wd_limit %0d, wait %0d cycles)", late, wdl, nwait))
            `CHK(recs_committed == q + 1, ("HW: record not committed after the late ACK (%0d of %0d)", recs_committed, q + 1))
            np = 0; spacing_ok = 1;
            for (kk = 1; kk < progress_cnt && kk < 4095; kk = kk + 1) begin
                if (prog_t[kk] > t0 + 20 && prog_t[kk + 1] < t0 + late - 4) begin
                    np = np + 1;
                    if (prog_t[kk + 1] - prog_t[kk] < 62 || prog_t[kk + 1] - prog_t[kk] > 66) spacing_ok = 0;
                end
            end
            `CHK(spacing_ok, ("HW: heartbeat spacing outside 62..66 cycles during the wait"))
            `CHK(np >= (late - 40) / 70 - 1, ("HW: only %0d heartbeat gaps seen in a wait of %0d cycles (every 64 required)", np, late))
            k_ack_mode = 0;
            if (fw_wr - fw_rd > 0) queue_ack(fw_wr - fw_rd, 0);
            repeat (20) @(posedge clk);
        end
    endtask

    // ring full and NO ACK: 0x08 at wd_limit after the later of the last ACK and the start of the wait, no 0x04
    task scen_full_no_ack(input integer wdl, input integer old_ack);
        integer q, t0, tlast_ack, dly, guard;
        begin
            phase_banner("full_no_ack");
            do_reset(4);
            ring_poison;
            set_profile(0); k_ack_mode = 1;
            wd_limit = wdl;
            q = RING_SIZE / 2048;
            for (i = 0; i < q; i = i + 1) send_record(rec_by_total(2048), 0, 0, 60000);
            wait_idle(60000);
            if (old_ack) begin
                queue_ack(2048, 0);
                repeat (20) @(posedge clk);
                send_record(rec_by_total(2048), 0, 0, 60000);
                wait_idle(60000);
                repeat (wdl + 300) @(posedge clk);                  // quiet time longer than wd_limit, nobody waiting
                `CHK(!fault_seen, ("HW: fault while idle (ring full, nobody waiting)"))
            end
            exp_fault = 1;
            progress_cnt = 0;
            tlast_ack = last_ack_cyc;
            t0 = cyc;
            timer_stop = 0;
            fork
                send_record(rec_by_total(2048), 0, 0, wdl * 4 + 20000);
                begin
                    guard = 0;
                    while (!fault_seen && guard < wdl * 3 + 2000 && !timer_stop) begin @(posedge clk); guard = guard + 1; end
                    repeat (4) @(posedge clk);
                    stop_producer;
                end
            join
            timer_stop = 1;
            `CHK(fault_seen, ("HW: no FAULT 0x08 after %0d cycles of waiting for ring space (wd_limit %0d)", cyc - t0, wdl))
            if (fault_seen) begin
                `CHK(fault_code_first === 8'h08, ("HW: ring-full timeout fault code 0x%02h, expected 0x08", fault_code_first))
                dly = fault_cyc - ((tlast_ack > t0) ? tlast_ack : t0);
                `CHK(dly >= wdl - 4, ("HW: fault after only %0d cycles of waiting (wd_limit %0d)", dly, wdl))
                `CHK(dly <= wdl + 140, ("HW: fault after %0d cycles of waiting (wd_limit %0d): not bounded", dly, wdl))
                $display("HW: ring-full timeout: fault 0x%02h %0d cycles after the wait began (wd_limit %0d)", fault_code_first, dly, wdl);
            end
            `CHK(!csr_wd_fired, ("HW: CSR watchdog (0x04) pre-empted the ring-full 0x08"))
            `CHK(commits == q + (old_ack ? 1 : 0), ("HW: a commit happened for the record that never got space (%0d)", commits))
            repeat (100) @(posedge clk);
            `CHK(fault === 1'b1, ("HW: fault not sticky"))
            exp_fault = 0;
            do_reset(4);
            `CHK(fault === 1'b0, ("HW: fault not cleared by reset"))
        end
    endtask

    function [31:0] badlen(input integer idx);
        begin
            case (idx)
                0: badlen = 32'd0;
                1: badlen = 32'd6148;
                2: badlen = 32'd6145;
                3: badlen = 32'd8192;
                4: badlen = 32'h0001_0000;
                default: badlen = 32'hFFFF_FFFC;
            endcase
        end
    endfunction

    task scen_badlen;
        integer v, n;
        begin
            phase_banner("badlen");
            for (v = 0; v < 6; v = v + 1) begin
                do_reset(4);
                set_profile(0); k_ack_mode = 0; wd_limit = 4096;
                exp_fault = 1;
                prod_busy = 1;
                send_desc_raw(0, badlen(v), 200);
                for (n = 0; n < 4; n = n + 1) begin
                    @(negedge clk);
                    tile_valid = 1'b1; tile_data = hpay[n]; tile_last = (n == 3);
                    t_b = cyc;
                    while (!(tile_ready === 1'b1) && cyc - t_b < 40 && !fault_seen) @(posedge clk);
                end
                @(negedge clk);
                tile_valid = 1'b0; scramble_tile;
                prod_busy = 0;
                t_b = cyc;
                while (!fault_seen && cyc - t_b < 400) @(posedge clk);
                repeat (4) @(posedge clk);
                `CHK(fault_seen, ("HW: byte_len %0d (invalid) did not raise a fault", badlen(v)))
                if (fault_seen) `CHK(fault_code_first === 8'h08, ("HW: byte_len %0d fault code 0x%02h, expected 0x08", badlen(v), fault_code_first))
                `CHK(commits == 0, ("HW: a record with the invalid byte_len %0d was committed", badlen(v)))
                exp_fault = 0;
            end
        end
    endtask

    task scen_w1_faults;
        integer m, kk, rbig, dly, tlast;
        begin
            phase_banner("w1_faults");
            rbig = -1;
            for (i = 0; i < nrec; i = i + 1) if (rf_nb(i) >= 40 && rbig < 0) rbig = i;
            for (m = 0; m < 2; m = m + 1) begin
                for (kk = 0; kk < 3; kk = kk + 1) begin
                    do_reset(4);
                    set_profile(0); k_ack_mode = 0; wd_limit = 4096;
                    u_ring.clr_beats;
                    u_ring.k_err_mode = m;
                    u_ring.k_err_beat = (kk == 0) ? 0 : (kk == 1 ? 7 : rf_nb(rbig));    // first, a middle, the head beat
                    exp_fault = 1;
                    fork
                        send_record(rbig, 0, 0, 3000);
                        begin
                            t_a = cyc;
                            while (!fault_seen && cyc - t_a < 3000) @(posedge clk);
                            repeat (4) @(posedge clk);
                            stop_producer;
                        end
                    join
                    `CHK(fault_seen, ("HW: wr_err (mode %0d, beat %0d) did not raise a fault", m, u_ring.k_err_beat))
                    if (fault_seen) `CHK(fault_code_first === 8'h07, ("HW: wr_err fault code 0x%02h, expected 0x07", fault_code_first))
                    `CHK(commits == 0, ("HW: commit after a failed write"))
                    u_ring.k_err_beat = -1; u_ring.k_err_mode = 0;
                    exp_fault = 0;
                end
            end
            do_reset(4);
            set_profile(0); k_ack_mode = 0; wd_limit = 4096;
            u_ring.k_stop_acks = u_ring.s_acks + 5;
            exp_fault = 1;
            fork
                send_record(rbig, 0, 0, DMA_TO * 3);
                begin
                    t_a = cyc;
                    while (!fault_seen && cyc - t_a < DMA_TO * 3) @(posedge clk);
                    repeat (4) @(posedge clk);
                    stop_producer;
                end
            join
            `CHK(fault_seen, ("HW: no ack for %0d cycles did not raise a fault", cyc - t_a))
            if (fault_seen) begin
                `CHK(fault_code_first === 8'h07, ("HW: ack timeout fault code 0x%02h, expected 0x07", fault_code_first))
                tlast = u_ring.s_last_ack_cyc;
                if (u_ring.s_last_acc_cyc > tlast) tlast = u_ring.s_last_acc_cyc;
                dly = fault_cyc - u_ring.s_last_ack_cyc;
                `CHK(fault_cyc - tlast <= DMA_TO + 40, ("HW: ack timeout fault %0d cycles after the last event (DMA_TIMEOUT %0d)", fault_cyc - tlast, DMA_TO))
                `CHK(dly >= DMA_TO - 4, ("HW: ack timeout fault only %0d cycles after the last ack (DMA_TIMEOUT %0d)", dly, DMA_TO))
                $display("HW: ack timeout: fault 0x%02h, %0d cycles after the last ack, %0d after the last request (DMA_TIMEOUT %0d)", fault_code_first, dly, fault_cyc - tlast, DMA_TO);
            end
            `CHK(!csr_wd_fired, ("HW: CSR watchdog (0x04) pre-empted the DMA timeout 0x07"))
            u_ring.k_stop_acks = -1;
            exp_fault = 0;
        end
    endtask

    task scen_wrap;
        integer kk;
        begin
            phase_banner("wrap");
            do_reset(4);
            set_profile(s_profile); k_ack_mode = 0; wd_limit = 4096;
            ring_poison;
            for (kk = 1; kk <= (quick ? 4 : 13); kk = kk + 1) begin
                goto_offset(RING_SIZE - 32 * kk);
                send_record(rec_by_total(32 + 32 * 8), 0, 0, 40000);
                wait_idle(40000);
                `CHK(ok_desc && ok_pay, ("HW: wrap record kk=%0d not accepted", kk))
            end
            goto_offset(0);
            send_record(rec_by_total(6176), 0, 0, 40000);
            wait_idle(40000);
            goto_offset(RING_SIZE - 32);
            send_record(rec_by_total(6176), 1, 0, 40000);
            wait_idle(40000);
            goto_offset(RING_SIZE - 32 * 6);
            send_record(rec_by_total(6176), 0, 30, 40000);
            wait_idle(40000);
        end
    endtask

    task scen_reset;
        integer off, step, rsel;
        begin
            phase_banner("reset");
            rsel = -1;
            for (i = 0; i < nrec; i = i + 1) if (rf_nb(i) >= 12 && rf_nb(i) <= 70 && rsel < 0) rsel = i;
            if (rsel < 0) rsel = 0;
            step = quick ? 5 : 1;
            for (off = 1; off < rf_nb(rsel) * 2 + 40; off = off + step) begin
                do_reset(4);
                set_profile(1); k_ack_mode = 0; wd_limit = 4096;
                ring_poison;
                fork
                    send_record(rsel, 0, 0, 600);
                    begin
                        repeat (off) @(posedge clk);
                        stop_producer;
                    end
                join
                do_reset(2);
                repeat (2) @(posedge clk);
                `CHK(wr_ptr === 32'd0 && rd_ptr === 32'd0 && free_bytes === RING_SIZE, ("HW: pointers after reset (offset %0d): wr %0d rd %0d free %0d", off, wr_ptr, rd_ptr, free_bytes))
                `CHK(busy === 1'b0 && commit_valid !== 1'b1 && wq_valid !== 1'b1, ("HW: not idle after reset (offset %0d): busy=%b wq_valid=%b", off, busy, wq_valid))
                send_record(rsel, 0, 0, 4000);
                wait_idle(4000);
                `CHK(commits == 1 && recs_committed == 1, ("HW: record after reset (offset %0d) not committed (commits %0d)", off, commits))
            end
        end
    endtask

    task scen_rand(input integer n);
        integer q, mode, rsel;
        begin
            phase_banner("rand");
            do_reset(4);
            ring_poison;
            for (q = 0; q < n; q = q + 1) begin
                set_profile(rndr(0, 2));
                k_ack_mode = 0;
                u_ring.k_rdy_pct = rndr(30, 256);
                rsel = rndr(0, nrec - 1);
                mode = rndr(0, 1);
                send_record(rsel, mode, rndr(0, 50), 80000);
                `CHK(ok_desc && ok_pay, ("HW: rand record %0d (%0d) not accepted/consumed", q, rsel))
                if (rndr(0, 9) == 0) wait_idle(80000);
            end
            wait_idle(100000);
            `CHK(rq_t == rq_h, ("HW: rand: records still in flight"))
        end
    endtask

    // ------------------------------------------------------------------ main
    reg [8*16-1:0] mode_s;
    initial begin
        checks = 0; errors = 0; verbose = 0; stopfail = 0; cyc = 0; rs = 32'h0BADC0DE;
        ring_base_r = RING_BASE; ack_valid = 0; ack_len = 0; wd_limit = 4096;
        head_valid = 0; tile_valid = 0; tile_data = 0; tile_last = 0; scramble_desc;
        fw_wr = 0; fw_rd = 0; k_ack_mode = 0; k_ack_dmin = 0; k_ack_dmax = 20; ackq_wr = 0; ackq_rd = 0;
        rq_h = 0; rq_t = 0; pay_cnt = 0; head_seen = 0; seen_vec = 0; cur_wr = 0; req_acc = 0; acked = 0;
        req_before_head = 0; recs_committed = 0; recs_offered = 0; recs_accepted = 0; tile_hs = 0; tile_hs_rec = 0;
        fault_seen = 0; exp_fault = 0; fault_cyc = 0; progress_cnt = 0; wd_cnt = 0; csr_wd_fired = 0;
        idle_chk_en = 1; last_real_cyc = 0; last_ack_cyc = 0; last_commit_cyc_p = 0; last_ack_cyc_p = 0;
        commits = 0; p_offering = 0; p_cur_rec = 0; abort_prod = 0; prod_busy = 0; desc_acc_cyc = 0;
        tile_first_cyc = 0; tile_last_cyc = 0; ok_desc = 1; ok_pay = 1; fault_code_first = 0; commit_window = 0;
        cmp_bad_beat = -1; timer_stop = 0; trace_from = 0; trace_to = -1;
        if (!$value$plusargs("TRACE_FROM=%d", trace_from)) trace_from = 0;
        if (!$value$plusargs("TRACE_TO=%d", trace_to)) trace_to = -1;
        if (!$value$plusargs("VECDIR=%s", vecdir) && !$value$plusargs("HEXDIR=%s", vecdir)) begin
            $display("TB_P10_HEAD_WRITER: FAIL (missing +VECDIR) checks=0 errors=1");
            $fatal(1, "no VECDIR");
        end
        if (!$value$plusargs("SEED=%d", i)) i = 1;
        rs = 32'h0BADC0DE ^ (i * 32'h9E3779B1);
        if (!$value$plusargs("PASSES=%d", s_passes)) s_passes = 1;
        if (!$value$plusargs("PROFILE=%d", s_profile)) s_profile = 1;
        verbose = $test$plusargs("VERBOSE");
        stopfail = $test$plusargs("STOPFAIL");
        quick = $test$plusargs("QUICK");
        if (!$value$plusargs("MODE=%s", mode_s)) mode_s = "real";
        load_vec;
        if (nrec == 0) begin
            $display("TB_P10_HEAD_WRITER: FAIL (no records in %0s) checks=0 errors=1", vecdir);
            $fatal(1, "no records");
        end
        u_ring.k_req1 = 0;
        tot_base = 24;
        set_profile(s_profile);
        do_reset(6);
        repeat (60) @(posedge clk);
        `CHK(head_ready === 1'b1, ("HW: head_ready not high while idle after reset"))
        `CHK(busy === 1'b0 && progress === 1'b0 && wq_valid === 1'b0 && commit_valid === 1'b0 && fault === 1'b0,
             ("HW: idle outputs after reset: busy=%b progress=%b wq_valid=%b commit=%b fault=%b", busy, progress, wq_valid, commit_valid, fault))
        `CHK(wr_ptr === 32'd0 && rd_ptr === 32'd0 && free_bytes === RING_SIZE, ("HW: pointers after reset wr=%0d rd=%0d free=%0d", wr_ptr, rd_ptr, free_bytes))
        if (mode_s == "real") begin
            ring_poison;
            scen_real;
            if (s_profile == 0) scen_perf;
        end else if (mode_s == "dir") begin
            ring_poison;
            scen_sizes;
            scen_exact_fill;
            if (RING_SIZE <= 32'h4000) scen_wrap;
            scen_full_wait(quick ? 700 : 4096, quick ? 500 : 3000, 0);
            scen_full_wait(700, 600, 1);
            scen_full_wait(130, 100, 0);
            scen_full_no_ack(quick ? 700 : 4096, 0);
            scen_full_no_ack(700, 1);
            scen_full_no_ack(130, 0);
            scen_badlen;
            scen_w1_faults;
            scen_reset;
            scen_rand(quick ? 20 : 60);
        end else begin
            scen_rand(quick ? 60 : 200);
        end
        repeat (40) @(posedge clk);
        `CHK(u_ring.s_viol_tot == 0, ("HW: ring model sniffer reported %0d violation(s)", u_ring.s_viol_tot))
        `CHK(checks > 100, ("HW: too few checks executed (%0d)", checks))
        if (errors == 0) begin
            $display("TB_P10_HEAD_WRITER: PASS checks=%0d errors=0", checks);
            $display("HW: records offered %0d accepted %0d, cycles %0d, ring beats written %0d", recs_offered, recs_accepted, cyc, u_ring.s_beats);
            $finish;
        end else begin
            $display("TB_P10_HEAD_WRITER: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "head writer testbench failed");
        end
    end
endmodule
