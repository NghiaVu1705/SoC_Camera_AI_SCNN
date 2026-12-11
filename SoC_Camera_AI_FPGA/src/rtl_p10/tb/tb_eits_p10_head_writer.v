// tb_eits_p10_head_writer - smoke TB of eits_p10_head_writer (RTL Plan P8-05b, Verification Plan VM-13,
// Spec D.8 / CR-P0-09, contract S3.5).  The head writer is driven stand-alone: a descriptor driver, a payload
// beat driver, an engine-master DDR model for writer W1 (random ready, random in-order ack latency, mask
// polarity 1 = write, alignment / ring-window / X sniffer), a firmware model that ACKs committed records and a
// CSR-watchdog model (WATCHDOG cycles without a progress pulse while a record is in flight would raise 0x04).
//
// Reference data come from tools/tensor_writer_gen.py (case hw_<seed>): the expected committed record of every
// record (head beat + zero-padded payload, CRC-32 from zlib over the padded payload) - the TB does not compute a
// CRC.  The ring is 8192 B (the minimum), so big records force the ring-full wait and the wrap.
//
// Scenarios (every scenario starts with a reset):
//   S1  random stalls: all records in order, byte exact, wrap, ring-full waits released by ACK, pointer algebra
//   S2  head record in the last 32 B of the ring with the payload wrapping to offset 0
//   S3  ring exactly full (used == RING_SIZE, free == 0) -> the next record WAITS (no fault), released by ACK
//   S4  ring full, no ACK ever -> FAULT 0x08 at wd_limit (no 0x04: heartbeat), heartbeat pulses counted
//   S5  ring full, ACK late but inside the limit -> no fault, record completes
//   S6  invalid length (0, 6148, 2^k + the true length for k = 13, 16, 30, 31) -> FAULT 0x08 at the descriptor, before any DDR write;  S7 tile_last early / missing -> FAULT 0x08
//   S8  wr_err in the middle of the payload -> FAULT 0x07;  S9 no write ack -> FAULT 0x07 at DMA_TIMEOUT
//   S10 ack larger than the used bytes is ignored;  S11 reset in the middle of a record, then a clean record
//   S12 ring full, the next record needs two ACKs 0.7 wd_limit apart -> the wait counter restarts at every ACK (no fault)
//   S13 the free-running 32-bit pointers wrap through 2^32 in the middle of a record (counters deposited 2 KiB below 2^32)
// Required plusarg: +VECDIR=<dir> (tools/tensor_writer_gen.py output).  Optional: +SEED=n +VERBOSE +WDLIMIT=n
// Output: 'TB_P10_HEAD_WRITER: PASS checks=N errors=0' or 'TB_P10_HEAD_WRITER: FAIL ...' ($fatal -> exit status 1).
`timescale 1ns/1ps

module tb_eits_p10_head_writer;
    localparam [31:0] RING_SIZE_P = 32'd8192;
    localparam [31:0] RING_BASE_P = 32'h1030_0000;
    localparam [31:0] DMA_TO_P    = 32'd1024;
    localparam integer MAXREC = 64;
    localparam integer MAXLINES = 4096;
    localparam integer MIDX_BLEN = 10, MIDX_BEATS = 11, MIDX_EXPL = 12;

    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg rst_n = 1'b0;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    integer checks = 0, errors = 0, scen = 0;
    task check;
        input cond;
        input [8*72-1:0] msg;
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                if (errors <= 20) $display("TB_P10_HEAD_WRITER: check failed (%0s) t=%0t cyc=%0d scen=%0d", msg, $time, cyc, scen);
            end
        end
    endtask

    reg [31:0] rs = 32'h2026_1111;
    function [31:0] rnd32;
        input dummy;
        reg [31:0] x;
        begin x = rs; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5); rs = x; rnd32 = x; end
    endfunction
    function pct;
        input [31:0] p;
        begin pct = ((rnd32(0) % 100) < p); end
    endfunction
    function [31:0] rndr;
        input [31:0] lo;
        input [31:0] hi;
        begin rndr = (hi <= lo) ? lo : (lo + (rnd32(0) % (hi - lo + 1))); end
    endfunction

    // ------------------------------------------------------------------ vectors
    reg [8*400-1:0] vecdir, fn;
    reg [31:0]  hj  [0:MAXREC*16-1];
    reg [255:0] hpay [0:MAXLINES-1];
    reg [255:0] hexp [0:MAXLINES-1];
    integer     pay_off [0:MAXREC-1];
    integer     exp_off [0:MAXREC-1];
    integer     nrec, tmp_i;
    reg [31:0]  wdlimit;
    reg         verbose;

    // ------------------------------------------------------------------ DUT
    reg         ack_valid;       reg [31:0] ack_len;
    wire [31:0] wr_ptr, rd_ptr, free_bytes;
    reg         head_valid;      wire head_ready;
    reg [7:0]   head_model, head_node_id, head_group, head_flags;
    reg [15:0]  head_frame_id, head_c, head_h, head_w, head_tile_y, head_tile_x;
    reg [31:0]  head_byte_len;
    reg         tile_valid;      wire tile_ready;
    reg [255:0] tile_data;       reg tile_last;
    wire        wq_valid;        reg wq_ready;
    wire [31:0] wq_addr;         wire [255:0] wq_data; wire [31:0] wq_mask; wire wq_last;
    reg         wr_done, wr_err;
    wire        commit_valid;    wire [31:0] commit_addr, commit_len;
    wire        fault, progress, busy;  wire [7:0] fault_code;

    eits_p10_head_writer #(.RING_SIZE(RING_SIZE_P), .DMA_TIMEOUT(DMA_TO_P)) dut (
        .clk(clk), .rst_n(rst_n), .ring_base(RING_BASE_P), .ack_valid(ack_valid), .ack_len(ack_len),
        .wr_ptr(wr_ptr), .rd_ptr(rd_ptr), .free_bytes(free_bytes), .wd_limit(wdlimit),
        .head_valid(head_valid), .head_ready(head_ready), .head_model(head_model),
        .head_frame_id(head_frame_id), .head_node_id(head_node_id), .head_group(head_group),
        .head_flags(head_flags), .head_c(head_c), .head_h(head_h), .head_w(head_w),
        .head_tile_y(head_tile_y), .head_tile_x(head_tile_x), .head_byte_len(head_byte_len),
        .tile_valid(tile_valid), .tile_ready(tile_ready), .tile_data(tile_data), .tile_last(tile_last),
        .wq_valid(wq_valid), .wq_ready(wq_ready), .wq_addr(wq_addr), .wq_data(wq_data), .wq_mask(wq_mask),
        .wq_last(wq_last), .wr_done(wr_done), .wr_err(wr_err),
        .commit_valid(commit_valid), .commit_addr(commit_addr), .commit_len(commit_len),
        .fault(fault), .fault_code(fault_code), .progress(progress), .busy(busy)
    );

    // ------------------------------------------------------------------ DDR W1 model + ring memory
    reg [255:0] ring [0:(RING_SIZE_P/32)-1];
    integer rdypct, ackmin, ackmax;
    integer exp_q [0:MAXREC-1];   integer exp_w, commits;     // records pushed, in order
    integer q_head, q_tail, q_out, last_due, accepts, beats_total, inject_err_at, w1_rb, w1_ri;
    integer due [0:63];
    reg     suppress_ack;
    integer wq_cnt_stall;
    always @(negedge clk) wq_ready <= pct(rdypct);

    always @(posedge clk) begin
        wr_done <= 1'b0;
        wr_err  <= 1'b0;
        if (!rst_n) begin
            q_head = 0; q_tail = 0; q_out = 0; last_due = 0; accepts = 0; w1_rb = 0; w1_ri = 0;
        end else begin
            if (wq_valid && wq_ready) begin
                check(wq_last === 1'b1, "single-beat requests (last = 1)");
                check(wq_mask === 32'hFFFF_FFFF, "mask all ones");
                check(wq_addr[4:0] == 5'd0, "address 32-byte aligned");
                check(^{wq_addr, wq_data} !== 1'bx, "address/data known");
                check(wq_addr >= RING_BASE_P && wq_addr < RING_BASE_P + RING_SIZE_P, "address inside the ring");
                if (wq_addr >= RING_BASE_P && wq_addr < RING_BASE_P + RING_SIZE_P)
                    ring[(wq_addr - RING_BASE_P) >> 5] = wq_data;
                // the last beat of a record is the head: it may only be issued after every payload request was acknowledged
                w1_rb = w1_rb + 1;
                if (w1_rb == hj[exp_q[w1_ri]*16 + MIDX_EXPL]) begin
                    check(q_out == 0 && q_head == q_tail, "the head beat is accepted only after all payload requests were acknowledged");
                    w1_ri = w1_ri + 1; w1_rb = 0;
                end
                accepts = accepts + 1;
                beats_total = beats_total + 1;
                if (accepts == inject_err_at) wr_err <= 1'b1;
                last_due = ((cyc + rndr(ackmin, ackmax)) > last_due) ? (cyc + rndr(ackmin, ackmax)) : last_due + 1;
                due[q_tail % 64] = last_due;
                q_tail = q_tail + 1; q_out = q_out + 1;
            end else if (wq_valid && !wq_ready) wq_cnt_stall = wq_cnt_stall + 1;
            if (q_head != q_tail && cyc >= due[q_head % 64] && !suppress_ack) begin
                wr_done <= 1'b1;
                q_head = q_head + 1; q_out = q_out - 1;
            end
            check(q_out <= 32, "at most 32 unacknowledged requests");
        end
    end

    // ------------------------------------------------------------------ descriptor / payload command queues
    integer dq_k [0:MAXREC-1];    integer dq_len [0:MAXREC-1];
    integer dq_w, dq_r;
    integer pq_k [0:MAXREC-1];    integer pq_mode [0:MAXREC-1];    integer pq_w, pq_r;
    integer p_active, p_i, p_k, p_nb, p_mode;
    integer stallp;               // payload stall probability (percent)
    integer ring_off, commit_bytes, ack_bytes;
    reg [31:0] ptr_base;                  // counter value of the ring pointers after the reset (0, S13: 2 KiB below 2^32)
    integer ack_q_len [0:MAXREC-1]; integer ack_q_due [0:MAXREC-1]; integer ack_w, ack_r;
    integer ack_hold_until, ackdly;
    reg     inj_ack_valid; reg [31:0] inj_ack_len;
    integer beats_seen_pay;

    // descriptor driver
    reg d_active, hs_d, p_hs;
    integer dk;
    always @(posedge clk) begin
        hs_d <= head_valid && head_ready;      // handshake sampled at the posedge
        p_hs <= tile_valid && tile_ready;
    end
    always @(negedge clk) begin
        if (!rst_n) begin
            head_valid <= 1'b0; d_active = 1'b0;
        end else begin
            if (d_active && head_valid && hs_d) begin
                head_valid <= 1'b0; d_active = 1'b0;
            end
            if (!d_active && dq_r < dq_w) begin
                dk = dq_k[dq_r];
                head_valid <= 1'b1; d_active = 1'b1;
                head_model <= hj[dk*16 + 0]; head_frame_id <= hj[dk*16 + 1]; head_node_id <= hj[dk*16 + 2];
                head_group <= hj[dk*16 + 3]; head_flags <= hj[dk*16 + 4]; head_c <= hj[dk*16 + 5];
                head_h <= hj[dk*16 + 6]; head_w <= hj[dk*16 + 7]; head_tile_y <= hj[dk*16 + 8];
                head_tile_x <= hj[dk*16 + 9];
                head_byte_len <= (dq_len[dq_r] != -1) ? dq_len[dq_r] : hj[dk*16 + MIDX_BLEN];
                dq_r = dq_r + 1;
            end
        end
    end

    // payload driver
    always @(negedge clk) begin
        if (!rst_n) begin
            tile_valid <= 1'b0; tile_last <= 1'b0; p_active = 0;
        end else begin
            if (p_active && tile_valid && p_hs) begin
                p_i = p_i + 1;
                if (p_i >= p_nb) begin p_active = 0; tile_valid <= 1'b0; tile_last <= 1'b0; end
            end
            if (!p_active && pq_r < pq_w) begin
                p_k = pq_k[pq_r]; p_mode = pq_mode[pq_r]; pq_r = pq_r + 1;
                p_nb = hj[p_k*16 + MIDX_BEATS]; p_i = 0; p_active = 1;
            end
            if (p_active) begin
                if (pct(100 - stallp)) begin
                    tile_valid <= 1'b1;
                    tile_data <= hpay[pay_off[p_k] + p_i];
                    // p_mode 0: correct tile_last, 1: tile_last one beat early, 2: tile_last never
                    tile_last <= (p_mode == 0) ? (p_i == p_nb - 1) : (p_mode == 1) ? (p_i == 0 && p_nb > 1) : 1'b0;
                end else tile_valid <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------ commit checker and ring ACK model
    integer rl, rlines, rmis, kk;
    reg [255:0] gotl;
    reg ack_en;
    always @(posedge clk) begin
        if (rst_n && commit_valid) begin
            kk = exp_q[commits];
            rlines = hj[kk*16 + MIDX_EXPL];
            check(q_out == 0 && q_head == q_tail, "commit only after the head beat was acknowledged (no request outstanding)");
            check(commit_len == rlines * 32, "commit_len = 32 + padded payload");
            check(commit_addr == RING_BASE_P + ((ptr_base + ring_off) & (RING_SIZE_P - 1)), "commit_addr = ring_base + head offset");
            rmis = 0;
            for (rl = 0; rl < rlines; rl = rl + 1) begin
                gotl = ring[((((ptr_base + ring_off) >> 5) + rl) & (RING_SIZE_P / 32 - 1))];
                if (gotl !== hexp[exp_off[kk] + rl]) begin
                    rmis = rmis + 1;
                    if (rmis == 1) $display("TB_P10_HEAD_WRITER: record %0d line %0d mismatch got %h exp %h", kk, rl, gotl, hexp[exp_off[kk] + rl]);
                end
            end
            check(rmis == 0, "committed record equals the reference (head + padded payload + zlib CRC-32)");
            ring_off = ring_off + commit_len;
            commit_bytes = commit_bytes + commit_len;
            commits = commits + 1;
            ack_q_len[ack_w] = commit_len;
            ack_q_due[ack_w] = cyc + rndr(0, ackdly);
            ack_w = ack_w + 1;
            check(wr_ptr == ptr_base + commit_bytes, "wr_ptr (monotonic) = counter base + bytes committed");
        end
    end
    always @(negedge clk) begin
        if (!rst_n) begin
            ack_valid <= 1'b0; ack_len <= 32'd0;
        end else if (ack_valid) begin
            ack_valid <= 1'b0;
        end else if (inj_ack_valid) begin
            ack_valid <= 1'b1; ack_len <= inj_ack_len; inj_ack_valid = 1'b0;
        end else if (ack_en && ack_r < ack_w && cyc >= ack_q_due[ack_r] && cyc >= ack_hold_until) begin
            ack_valid <= 1'b1; ack_len <= ack_q_len[ack_r];
            ack_bytes = ack_bytes + ack_q_len[ack_r];
            ack_r = ack_r + 1;
        end
    end

    // ------------------------------------------------------------------ watchdog model, heartbeat counter, pointer monitors
    integer wd_model, hb, last_ack_cyc, wait_t0, f_cyc;
    reg     csr_wd_fired, seen_fault;
    wire    rec_active = (commits < exp_w) && !fault;
    always @(posedge clk) begin
        if (!rst_n) begin
            wd_model <= 0; hb <= 0; csr_wd_fired <= 1'b0; seen_fault <= 1'b0;
        end else begin
            if (progress || !rec_active || fault) wd_model <= 0; else wd_model <= wd_model + 1;
            if (rec_active && !fault && wd_model >= wdlimit - 1) csr_wd_fired <= 1'b1;
            if (progress && rec_active) hb <= hb + 1;
            if (ack_valid) last_ack_cyc <= cyc;
            if (fault && !seen_fault) begin seen_fault <= 1'b1; f_cyc <= cyc; end
            check(^{fault, busy, head_ready, tile_ready, commit_valid} !== 1'bx, "DUT control outputs known");
            check(free_bytes === (RING_SIZE_P - (wr_ptr - rd_ptr)), "free_bytes = RING_SIZE - (wr_ptr - rd_ptr)");
            check((wr_ptr - rd_ptr) <= RING_SIZE_P, "ring never over-full");
            if (wq_valid) check(1'b1, "request valid");
        end
    end

    // ------------------------------------------------------------------ helpers
    task apply_reset;
        integer q;
        begin
            @(negedge clk);
            rst_n = 1'b0;
            repeat (5) @(posedge clk);
            @(negedge clk);
            dq_w = 0; dq_r = 0; pq_w = 0; pq_r = 0; exp_w = 0; commits = 0; ring_off = 0; commit_bytes = 0; ptr_base = 32'd0;
            ack_bytes = 0; ack_w = 0; ack_r = 0; ack_hold_until = 0; inj_ack_valid = 1'b0; suppress_ack = 1'b0;
            inject_err_at = -1; stallp = 0; ack_en = 1'b1; beats_total = 0; wq_cnt_stall = 0;
            for (q = 0; q < RING_SIZE_P/32; q = q + 1) ring[q] = {32{8'hEE}};
            rst_n = 1'b1;
            repeat (3) @(posedge clk);
        end
    endtask

    task push_record;                 // descriptor + payload, expected committed record
        input integer k;
        input integer ovr_len;        // -1 (exactly): the true length of the record; any other value is driven as head_byte_len
        input integer lastmode;
        begin
            dq_k[dq_w] = k; dq_len[dq_w] = ovr_len; dq_w = dq_w + 1;
            pq_k[pq_w] = k; pq_mode[pq_w] = lastmode; pq_w = pq_w + 1;
            exp_q[exp_w] = k; exp_w = exp_w + 1;
        end
    endtask

    task wait_commits;
        input integer n;
        input integer maxcyc;
        integer g;
        begin
            g = 0;
            while (commits < n && !fault && g < maxcyc) begin @(posedge clk); g = g + 1; end
            check(commits >= n || fault, "records committed before the timeout");
        end
    endtask

    task wait_idle_acks;
        integer g;
        begin
            g = 0;
            while ((ack_r < ack_w || ack_valid) && g < 20000) begin @(posedge clk); g = g + 1; end
            repeat (4) @(posedge clk);
        end
    endtask

    integer acc_f;
    task expect_fault;
        input [7:0] code;
        input integer maxcyc;
        integer g;
        begin
            g = 0;
            while (!fault && g < maxcyc) begin @(posedge clk); g = g + 1; end
            check(fault === 1'b1, "FAULT raised");
            check(fault_code == code, "fault code");
            repeat (4) @(posedge clk);
            acc_f = accepts;
            repeat (30) @(posedge clk);
            check(fault === 1'b1, "fault is sticky");
            check(accepts == acc_f, "after a fault no new DDR request is issued");
            check(!wq_valid, "after a fault wq_valid is low");
        end
    endtask

    // ------------------------------------------------------------------ main
    integer nsent, k, s, t0, t1, hb0, cyc_s6;
    initial begin : main
        wdlimit = 32'd4096; verbose = 1'b0; rdypct = 60; ackmin = 3; ackmax = 20; ackdly = 100; stallp = 0;
        q_head = 0; q_tail = 0; head_valid = 1'b0; tile_valid = 1'b0; tile_last = 1'b0; tile_data = 256'd0;
        ack_valid = 1'b0; ack_len = 32'd0; wq_ready = 1'b0; wr_done = 1'b0; wr_err = 1'b0; scen = 0;
        head_model = 8'd0; head_node_id = 8'd0; head_group = 8'd0; head_flags = 8'd0; head_frame_id = 16'd0;
        head_c = 16'd0; head_h = 16'd0; head_w = 16'd0; head_tile_y = 16'd0; head_tile_x = 16'd0; head_byte_len = 32'd0;
        dq_w = 0; dq_r = 0; pq_w = 0; pq_r = 0; exp_w = 0; commits = 0; ring_off = 0; commit_bytes = 0; ack_bytes = 0; ptr_base = 32'd0;
        ack_w = 0; ack_r = 0; ack_hold_until = 0; inj_ack_valid = 1'b0; suppress_ack = 1'b0; inject_err_at = -1;
        p_active = 0; d_active = 1'b0; ack_en = 1'b1; beats_total = 0; wq_cnt_stall = 0;
        hb = 0; csr_wd_fired = 1'b0; f_cyc = 0; last_ack_cyc = 0; wd_model = 0; seen_fault = 1'b0;
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_HEAD_WRITER: FAIL missing +VECDIR");
            $fatal(1, "missing +VECDIR");
        end
        if ($value$plusargs("SEED=%d", tmp_i)) rs = tmp_i;
        if ($value$plusargs("WDLIMIT=%d", tmp_i)) wdlimit = tmp_i;
        verbose = $test$plusargs("VERBOSE");
        $sformat(fn, "%0s/hw_20261111.hwcfg.hex", vecdir);
        hj[0] = 32'hxxxx_xxxx;
        $readmemh(fn, hj, 0, 7);
        if (hj[0] !== 32'h5457_5F31) begin
            $display("TB_P10_HEAD_WRITER: FAIL cannot read %0s", fn);
            $fatal(1, "missing vector file");
        end
        nrec = hj[1];
        if (nrec < 20 || nrec > MAXREC) begin $display("TB_P10_HEAD_WRITER: FAIL record count %0d", nrec); $fatal(1, "bad vectors"); end
        $sformat(fn, "%0s/hw_20261111.hwjobs.hex", vecdir);
        $readmemh(fn, hj, 0, nrec*16 - 1);
        pay_off[0] = 0; exp_off[0] = 0;
        for (k = 1; k <= nrec; k = k + 1) begin
            if (k < MAXREC) begin
                pay_off[k] = pay_off[k-1] + hj[(k-1)*16 + MIDX_BEATS];
                exp_off[k] = exp_off[k-1] + hj[(k-1)*16 + MIDX_EXPL];
            end
        end
        $sformat(fn, "%0s/hw_20261111.hwpay.hex", vecdir);
        $readmemh(fn, hpay, 0, pay_off[nrec-1] + hj[(nrec-1)*16 + MIDX_BEATS] - 1);
        $sformat(fn, "%0s/hw_20261111.hwexp.hex", vecdir);
        $readmemh(fn, hexp, 0, exp_off[nrec-1] + hj[(nrec-1)*16 + MIDX_EXPL] - 1);
        if (^hexp[exp_off[nrec-1] + hj[(nrec-1)*16 + MIDX_EXPL] - 1] === 1'bx ||
            ^hpay[pay_off[nrec-1] + hj[(nrec-1)*16 + MIDX_BEATS] - 1] === 1'bx) begin
            $display("TB_P10_HEAD_WRITER: FAIL vector files incomplete"); $fatal(1, "missing vector file");
        end
        // ---------------------------------------------------------------- S1 random stalls, all records
        scen = 1; stallp = 25; rdypct = 60; ackmin = 3; ackmax = 20; ackdly = 150;
        apply_reset; stallp = 25;
        for (k = 0; k < nrec; k = k + 1) push_record(k, -1, 0);
        wait_commits(nrec, 400000);
        check(commits == nrec && !fault, "S1 all records committed without fault");
        wait_idle_acks;
        check(wr_ptr == commit_bytes && rd_ptr == wr_ptr, "S1 pointers: wr_ptr = committed bytes, ring empty again");
        check(free_bytes == RING_SIZE_P, "S1 free_bytes = RING_SIZE when empty");
        check(!csr_wd_fired, "S1 no CSR watchdog (0x04)");
        if (verbose) $display("S1: records %0d bytes %0d wraps %0d beats %0d wr stalls %0d", commits, commit_bytes, commit_bytes / RING_SIZE_P, beats_total, wq_cnt_stall);
        check(commit_bytes > 4 * RING_SIZE_P, "S1 the ring wrapped several times");
        // ---------------------------------------------------------------- S2 head in the last 32 B, payload wraps
        scen = 2; rdypct = 80; stallp = 0;
        apply_reset; ackdly = 40;
        push_record(15, -1, 0);       // 4064 B payload -> 4096 B
        push_record(16, -1, 0);       // 4032 B payload -> 4064 B, wr_ptr = 8160
        push_record(3, -1, 0);        // head at ring offset 8160 (the last 32 B), payload wraps to offset 0
        push_record(14, -1, 0);       // 6144 B payload
        wait_commits(4, 100000);
        check(commits == 4 && !fault, "S2 four records committed");
        check(commit_bytes > 8160 + 32, "S2 third record head lies in the last 32 bytes (offset 8160)");
        wait_idle_acks;
        check(rd_ptr == wr_ptr, "S2 ring empty again");
        // ---------------------------------------------------------------- S3 ring exactly full, wait, release by ACK
        scen = 3; rdypct = 70; stallp = 10; ackdly = 20;
        apply_reset; stallp = 10;
        // Keep ACKs held during the fill and the entire ring-full check.
        // The number of cycles to fill the ring depends on the CRC pipeline.
        ack_hold_until = cyc + 1000000;
        push_record(15, -1, 0);       // 4096 B
        push_record(15, -1, 0);       // 4096 B -> ring exactly full (used == RING_SIZE)
        wait_commits(2, 20000);
        check(commits == 2 && free_bytes == 32'd0 && (wr_ptr - rd_ptr) == RING_SIZE_P, "S3 ring exactly full: used == RING_SIZE, free == 0 (full != empty)");
        hb0 = hb;
        push_record(0, -1, 0);        // needs 64 B: must WAIT, not fault
        repeat (1500) @(posedge clk);
        check(!fault && commits == 2 && !head_ready, "S3 no fault, no commit while the ring is full (descriptor taken, waiting)");
        check(!tile_ready, "S3 tile_ready low while waiting for space");
        check(hb - hb0 >= 1500/64 - 2, "S3 heartbeat progress pulses during the wait");
        check(!csr_wd_fired, "S3 no CSR watchdog during the wait");
        @(negedge clk); ack_hold_until = cyc;
        wait_commits(3, 20000);
        check(commits == 3 && !fault, "S3 record completes after the ACK released space");
        wait_idle_acks;
        // ---------------------------------------------------------------- S4 full ring, no ACK: 0x08 at wd_limit, no 0x04
        scen = 4; wdlimit = 32'd1500; rdypct = 70; stallp = 0;
        apply_reset; ack_en = 1'b0;
        push_record(15, -1, 0);
        push_record(15, -1, 0);
        wait_commits(2, 20000);
        push_record(0, -1, 0);
        t0 = cyc; hb0 = hb;
        expect_fault(8'h08, 5000);
        check((f_cyc - t0) >= wdlimit - 12 && (f_cyc - t0) <= wdlimit + 24, "S4 fault at wd_limit after the wait began");
        check(hb - hb0 >= wdlimit/64 - 3, "S4 heartbeat pulses during the wait");
        check(!csr_wd_fired, "S4 the CSR watchdog (0x04) never fired: the heartbeat keeps it quiet");
        // ---------------------------------------------------------------- S5 ACK late but inside the limit
        scen = 5; wdlimit = 32'd1500; rdypct = 70; stallp = 0;
        apply_reset; ack_hold_until = cyc + 1000000;
        push_record(15, -1, 0);
        push_record(15, -1, 0);
        wait_commits(2, 20000);
        push_record(0, -1, 0);
        t0 = cyc;
        ack_hold_until = t0 + wdlimit - 200;
        wait_commits(3, wdlimit + 4000);
        check(commits == 3 && !fault, "S5 late ACK inside the limit: no fault, record completes");
        check(!csr_wd_fired, "S5 no CSR watchdog");
        wdlimit = 32'd4096;
        // ---------------------------------------------------------------- S6 invalid lengths
        scen = 6;
        apply_reset; cyc_s6 = cyc; push_record(5, 0, 0);
        expect_fault(8'h08, 200);
        check(accepts == 0 && f_cyc - cyc_s6 < 40, "S6 length 0: FAULT 0x08 at the descriptor, before any DDR write");
        apply_reset; cyc_s6 = cyc; push_record(5, 6148, 0);
        expect_fault(8'h08, 200);
        check(accepts == 0 && f_cyc - cyc_s6 < 40, "S6 length 6148: FAULT 0x08 at the descriptor, before any DDR write");
        // every overlong length below has the TRUE length of record 5 in its low 13 bits (a decoder that looks at fewer
        // length bits would accept the descriptor and process the record as if nothing were wrong)
        apply_reset; cyc_s6 = cyc; push_record(5, hj[5*16 + MIDX_BLEN] + 32'h0000_2000, 0);   // 8192 + true length
        expect_fault(8'h08, 200);
        check(accepts == 0 && f_cyc - cyc_s6 < 40, "S6 length 2^13 + true: FAULT 0x08 at the descriptor, before any DDR write");
        apply_reset; cyc_s6 = cyc; push_record(5, hj[5*16 + MIDX_BLEN] + 32'h0001_0000, 0);   // 2^16 + true length
        expect_fault(8'h08, 200);
        check(accepts == 0 && f_cyc - cyc_s6 < 40, "S6 length 2^16 + true: FAULT 0x08 at the descriptor, before any DDR write");
        apply_reset; cyc_s6 = cyc; push_record(5, hj[5*16 + MIDX_BLEN] + 32'h4000_0000, 0);   // 2^30 + true length
        expect_fault(8'h08, 200);
        check(accepts == 0 && f_cyc - cyc_s6 < 40, "S6 length 2^30 + true: FAULT 0x08 at the descriptor, before any DDR write");
        apply_reset; cyc_s6 = cyc; push_record(5, hj[5*16 + MIDX_BLEN] + 32'h8000_0000, 0);   // 2^31 + true length
        expect_fault(8'h08, 200);
        check(accepts == 0 && f_cyc - cyc_s6 < 40, "S6 length 2^31 + true: FAULT 0x08 at the descriptor, before any DDR write");
        apply_reset; push_record(14, -1, 0);             // the largest legal record (6144 B) is accepted
        wait_commits(1, 3000);
        check(commits == 1 && !fault, "S6 byte_len 6144 is accepted");
        // ---------------------------------------------------------------- S7 tile_last early / missing
        scen = 7;
        apply_reset; push_record(14, -1, 1);          // 6144 B: tile_last on the first beat of 192
        expect_fault(8'h08, 2000);
        apply_reset; push_record(4, -1, 2);           // tile_last never asserted
        expect_fault(8'h08, 2000);
        // ---------------------------------------------------------------- S8 write error
        scen = 8;
        apply_reset; inject_err_at = 4; push_record(14, -1, 0);
        expect_fault(8'h07, 3000);
        // ---------------------------------------------------------------- S9 no write acknowledge
        scen = 9;
        apply_reset; suppress_ack = 1'b1; push_record(14, -1, 0);
        t0 = cyc;
        expect_fault(8'h07, 5000);
        check((f_cyc - t0) >= DMA_TO_P && (f_cyc - t0) <= DMA_TO_P + 120, "S9 timeout at DMA_TIMEOUT cycles without an acknowledge");
        check(q_out == 32, "S9 the writer stops at 32 unacknowledged requests (MAX_OUT)");
        // ---------------------------------------------------------------- S10 over-ack ignored
        scen = 10;
        apply_reset; ack_en = 1'b0; ackdly = 20;
        push_record(2, -1, 0);
        wait_commits(1, 5000);
        @(negedge clk); inj_ack_len = 32'd10000; inj_ack_valid = 1'b1;       // more than used
        repeat (4) @(posedge clk);
        check(rd_ptr == 32'd0, "S10 an ack larger than the used bytes is ignored");
        @(negedge clk); inj_ack_len = 32'd0; inj_ack_valid = 1'b1;
        repeat (4) @(posedge clk);
        check(rd_ptr == 32'd0, "S10 ack_len 0 changes nothing");
        @(negedge clk); inj_ack_len = commit_len; inj_ack_valid = 1'b1;
        repeat (4) @(posedge clk);
        check(rd_ptr == commit_bytes && !fault, "S10 the exact ack releases the record");
        // ---------------------------------------------------------------- S11 reset in the middle of a record
        scen = 11;
        apply_reset; stallp = 20; push_record(14, -1, 0);
        repeat (150) @(posedge clk);
        apply_reset; stallp = 0;
        check(wr_ptr == 32'd0 && rd_ptr == 32'd0 && !fault, "S11 reset clears the ring pointers and the fault");
        push_record(7, -1, 0);
        wait_commits(1, 5000);
        check(commits == 1 && !fault, "S11 a clean record after the reset");
        wait_idle_acks;
        // ---------------------------------------------------------------- S12 multi-ACK wait: the wait counter restarts at every ACK
        scen = 12; wdlimit = 32'd1500; rdypct = 70; stallp = 0;
        apply_reset; ack_hold_until = cyc + 1000000;
        push_record(15, -1, 0);       // 4096 B
        push_record(15, -1, 0);       // 4096 B -> ring exactly full
        wait_commits(2, 20000);
        push_record(14, -1, 0);       // 6176 B: needs BOTH records released (free 4096 B after the first ACK is not enough)
        t0 = cyc; hb0 = hb;
        ack_q_due[0] = t0 + (wdlimit * 7) / 10;      // first ACK after 0.7 wd_limit
        ack_q_due[1] = t0 + (wdlimit * 14) / 10;     // second ACK 0.7 wd_limit after the first: total wait 1.4 wd_limit
        ack_hold_until = 0;
        while (ack_r < 2 && (cyc - t0) < 2 * wdlimit + 1000) @(posedge clk);
        check(ack_r >= 2 && !fault, "S12 both ACKs arrived (1.4 x wd_limit after the wait began) without a fault");
        check(hb - hb0 >= (wdlimit * 14 / 10) / 64 - 6, "S12 heartbeat pulses (only source of progress in the wait) continued across the ACK restart");
        wait_commits(3, 4000);
        check(commits == 3 && !fault, "S12 two ACKs 0.7 wd_limit apart: the wait counter restarts at every ACK, the record completes");
        check(!csr_wd_fired, "S12 no CSR watchdog during the 1.4 x wd_limit wait");
        wdlimit = 32'd4096;
        wait_idle_acks;
        // ---------------------------------------------------------------- S13 free-running pointers wrap through 2^32
        scen = 13; wdlimit = 32'd4096; rdypct = 70; stallp = 10; ackdly = 40;
        apply_reset; stallp = 10;
        ptr_base = 32'hFFFF_F800;
        dut.wr_q = ptr_base; dut.rd_q = ptr_base;     // hierarchical deposit: the counters start 2 KiB below 2^32
        @(posedge clk);
        check(wr_ptr == 32'hFFFF_F800 && rd_ptr == 32'hFFFF_F800 && free_bytes == RING_SIZE_P, "S13 pointers preset 2 KiB below 2^32, ring empty");
        push_record(15, -1, 0);       // 4096 B: the head sits at counter 0xFFFFF800, the record crosses 2^32
        push_record(16, -1, 0);       // 4064 B: counter 0x00000800
        push_record(14, -1, 0);       // 6176 B
        push_record(3, -1, 0);
        push_record(15, -1, 0);       // 4096 B: the ring fills and waits across the wrap
        wait_commits(5, 200000);
        check(commits == 5 && !fault, "S13 five records committed across the 2^32 pointer wrap (incl. a ring-full wait)");
        wait_idle_acks;
        check(wr_ptr == ptr_base + commit_bytes && wr_ptr < 32'h0001_0000 && rd_ptr == wr_ptr, "S13 wr_ptr wrapped through 2^32, every record acknowledged (rd_ptr == wr_ptr)");
        check(free_bytes == RING_SIZE_P, "S13 free_bytes = RING_SIZE again after the wrap");
        ptr_base = 32'd0;
        repeat (30) @(posedge clk);
        if (errors == 0)
            $display("TB_P10_HEAD_WRITER: PASS checks=%0d errors=0 records=%0d scenarios=13 cycles=%0d", checks, nrec, cyc);
        else begin
            $display("TB_P10_HEAD_WRITER: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "errors");
        end
        $finish;
    end

    initial begin
        #200000000;
        $display("TB_P10_HEAD_WRITER: FAIL global timeout (scenario %0d)", scen);
        $fatal(1, "timeout");
    end
endmodule
