// tb_eits_p10_tensor_writer - smoke TB of eits_p10_tensor_writer (+ eits_p10_head_writer) around the REAL
// canonical eits_output_store (legacy shell) on the vendor BSRAM model (prim_sim.v).  RTL Plan P12-06,
// Verification Plan VM-17 (tensor writer) and VM-13 (head record v2, ring), contract S3.4 / S3.5 / S8.
//
// A bus functional model plays the part of the tile controller / node_exec: for every job of the case it
// BANK_BINDs / CLAIMs the typed regions through the store control port, fills the claimed region through the
// store write port exactly like the tile controller (typed S8 or S32 words, global pixel bookkeeping), SEALs,
// hands the job to the writer (tw_req), waits for tw_done, RETIREs with the writer's useful-byte certificate and
// RELEASEs, claiming the region again for job j+2; the two regions alternate, so the fill of command j+1
// overlaps the drain of command j.  The DDR side is an engine-master model (random ready, random in-order ack
// latency, byte-enable write 1 = write, window / alignment / empty-mask / X sniffer).
//
// S8 cases: the expected DDR image is the golden (or random) CHW tensor at its heap address plus an untouched
// poison background; every job is also checked for its exact write-beat count (no extra beats) and its
// certificate.  HEAD cases: every committed record (head beat + padded payload + CRC-32) is compared with the
// reference ring produced by tools/tensor_writer_gen.py (zlib CRC), the ring is small (16 KiB) so the payload
// wraps and the ring-full wait happens, a firmware model ACKs records with random delay.
//
// Required plusargs:  +VECDIR=<dir>  directory written by tools/tensor_writer_gen.py
//                     +CASE=<name>   case name (files <name>.cfg.hex, .jobs.hex, .src.hex, .ring.hex)
//                     optional +CASE2/+CASE3/+CASE4=<name>: further cases run back to back in the SAME simulation without
//                     a reset (S8 and HEAD cases may be mixed; the H*W cache, the funnel and the ring state carry over)
// Optional plusargs:  +SEED=n (default 20261111)  +RDYPCT=p (W0/W1 ready probability, default 60)
//   +ACKMIN=n +ACKMAX=n (DDR ack latency, default 3..24)  +FILLPCT=p (store write probability, default 85)
//   +POPPCT=p (tw_done_ready probability, default 70)  +WDLIMIT=n (wd_limit, default 4096)
//   +ACKDLY=n (ring ACK delay 0..n cycles, default 60)  +MODE=normal|noack|late  (HEAD ring tests: noack = the
//   firmware never ACKs -> FAULT 0x08 at wd_limit, late = the first ACK comes just inside the limit; both also
//   assert that no stretch of more than 70 cycles passes without a progress pulse: the 64-cycle heartbeat)
//   +PERF (assert the ideal-timing bounds: 1 pixel/cycle drain, job time)   +VERBOSE   +OUTDIR=<dir>
//   +INJ=mask|pixel|target|format|shape|shape2..shape7|wrerr|nowdone|stray  negative controls injected at job 1 (mask/pixel/
//   target/format corrupt the drain responses, shape = th*tw != pixels, shape2 = non-prefix lane mask, shape3 = group
//   11, shape4/5 = H/W 0, shape6 = tw 17, shape7 = th 9: every illegal job violates exactly one shape rule; wrerr
//   raises wr_err on the 5th write beat, nowdone withholds every write acknowledge, stray = a response while the
//   writer is idle); PASS means the DUT raised the
//   expected FAULT code (0x0B, 0x02, 0x07)   +NEGCERT  the RETIRE certificate is wrong: the STORE must fault
//   +RSTAT=<n>  first run job 0 and apply a dp reset n cycles after its tw_req handshake (any state of the
//   writer), then run the whole case clean
// Output: 'TB_P10_TENSOR_WRITER: PASS case=<c> checks=N errors=0 ...' or 'TB_P10_TENSOR_WRITER: FAIL ...'
//         (non-zero exit status through $fatal).
`timescale 1ns/1ps

module tb_eits_p10_tensor_writer;
    // ------------------------------------------------------------------ constants / file layout
    localparam [31:0] RING_SIZE_P = 32'd16384;
    localparam [31:0] RING_BASE_P = 32'h1030_0000;
    localparam integer MAXJ = 1024;
    localparam integer CFG_MAGIC = 0, CFG_NJOBS = 1, CFG_KIND = 2, CFG_C = 3, CFG_H = 4, CFG_W = 5,
                       CFG_BASE = 6, CFG_MEMBASE = 7, CFG_MEMLINES = 8, CFG_LEASE_LO = 9, CFG_LEASE_HI = 10,
                       CFG_JOB_LO = 11, CFG_JOB_HI = 12, CFG_CORR = 13, CFG_ELEMS = 14, CFG_TOTBEATS = 15,
                       CFG_RINGLINES = 16, CFG_RINGSIZE = 17, CFG_FRAME = 18, CFG_MODEL = 19, CFG_NODE = 20;
    localparam integer J_FMT = 0, J_GROUP = 1, J_C = 2, J_H = 3, J_W = 4, J_TY = 5, J_TX = 6, J_TH = 7,
                       J_TW = 8, J_PIXELS = 9, J_MASK = 10, J_BASE = 11, J_CLAIM = 12, J_DRAIN = 13,
                       J_HFLAGS = 14, J_NODE = 15, J_MODEL = 16, J_FRAME = 17, J_EXPBEATS = 18,
                       J_EXPUSEFUL = 19, J_EXPLINES = 20, J_DESC0 = 21, J_WORDS = 32;

    // ------------------------------------------------------------------ clock / reset
    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg rst_n = 1'b0;
    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    GSR GSR (.GSRI(1'b1));

    // ------------------------------------------------------------------ checks
    integer checks = 0;
    integer errors = 0;
    reg     verbose = 1'b0;
    reg [8*400-1:0] casename;
    task check;
        input cond;
        input [8*72-1:0] msg;
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                if (errors <= 20) $display("TB_P10_TENSOR_WRITER: check failed (%0s) t=%0t cyc=%0d", msg, $time, cyc);
            end
        end
    endtask

    // ------------------------------------------------------------------ random numbers (xorshift32)
    reg [31:0] rs = 32'h2026_1111;
    function [31:0] rnd32;
        input dummy;
        reg [31:0] x;
        begin
            x = rs; x = x ^ (x << 13); x = x ^ (x >> 17); x = x ^ (x << 5);
            rs = x; rnd32 = x;
        end
    endfunction
    function pct;
        input [31:0] p;
        begin pct = ((rnd32(0) % 100) < p); end
    endfunction
    function [31:0] rndr;           // uniform in [lo, hi]
        input [31:0] lo;
        input [31:0] hi;
        begin rndr = (hi <= lo) ? lo : (lo + (rnd32(0) % (hi - lo + 1))); end
    endfunction

    // ------------------------------------------------------------------ plusargs and vectors
    reg [8*400-1:0] vecdir, outdir, mode_s, inj_s, fn, logname;
    integer seed_i, rdypct, ackmin, ackmax, fillpct, poppct, ackdly, rstat, tmp_i, inj_sel, logf;
    reg [31:0] wdlimit;
    reg perf_en, noack_en, late_en, neg_cert, inj_en;
    reg [31:0] cfg [0:31];
    reg [31:0] jw [0:MAXJ*J_WORDS-1];
    reg [7:0]  src8 [0:786431];
    reg [31:0] src32 [0:262143];
    reg [255:0] expring [0:32767];
    reg [255:0] mem_t [0:32767];
    reg [255:0] mem_r [0:(RING_SIZE_P/32)-1];
    integer njobs, kind, C_, H_, W_, elems, memlines, totbeats;
    reg [31:0] base_, membase_;

    // ------------------------------------------------------------------ DUT and store wires
    reg         tw_req_valid;  wire tw_req_ready;
    reg         tw_fmt, tw_region;
    reg [8:0]   tw_pixels;     reg [3:0] tw_th;    reg [4:0] tw_tw;
    reg [15:0]  tw_ty, tw_tx, tw_H, tw_W;
    reg [7:0]   tw_C;          reg [3:0] tw_group; reg [11:0] tw_lane_mask;
    reg [31:0]  tw_dst_base, tw_claim_tag, tw_drain_tag_base;
    reg [63:0]  tw_id_lease, tw_id_job;  reg [31:0] tw_id_corr;
    reg [1:0]   tw_model;      reg [15:0] tw_frame_id; reg [7:0] tw_node, tw_hflags;
    wire        tw_done_valid; reg tw_done_ready; wire [31:0] tw_done_useful_bytes; wire tw_done_error;

    wire [1:0]  drain_target;  wire [63:0] drain_lease, drain_job; wire [31:0] drain_bank_corr, drain_descriptor_tag;
    wire        drain_valid;   wire [7:0] drain_local_pixel; wire [31:0] drain_tag; wire drain_ready;
    wire        rsp_valid, rsp_ready;
    wire [1:0]  rsp_target_s, rsp_format_s;   wire [63:0] rsp_lease, rsp_job; wire [31:0] rsp_bank_corr, rsp_descriptor_tag, rsp_tag;
    wire [11:0] rsp_lane_mask_s; wire [7:0] rsp_local_pixel_s; wire [15:0] rsp_global_pixel; wire [383:0] rsp_payload;

    // negative-control injection between store and DUT: from the 4th response of job 1 on
    integer job_idx, n_resp_job;
    reg     job_active, inj_on;
    wire [11:0] inj_mask_x = (inj_en && inj_sel == 1 && inj_on) ? 12'h001 : 12'h000;
    wire [7:0]  inj_pix_x  = (inj_en && inj_sel == 2 && inj_on) ? 8'h01 : 8'h00;
    wire [1:0]  inj_tgt_x  = (inj_en && inj_sel == 3 && inj_on) ? 2'b10 : 2'b00;
    wire [1:0]  inj_fmt_x  = (inj_en && inj_sel == 4 && inj_on) ? 2'b01 : 2'b00;
    // stray response (INJ=stray): a response while the writer has no job (the store never produces one)
    reg  inj_stray;
    wire rsp_valid_d = rsp_valid | inj_stray;
    wire [11:0] rsp_lane_mask   = rsp_lane_mask_s ^ inj_mask_x;
    wire [7:0]  rsp_local_pixel = rsp_local_pixel_s ^ inj_pix_x;
    wire [1:0]  rsp_target      = rsp_target_s ^ inj_tgt_x;
    wire [1:0]  rsp_format      = rsp_format_s ^ inj_fmt_x;

    wire        wq_valid_w0;  reg wq_ready_w0;  wire [31:0] wq_addr_w0;  wire [255:0] wq_data_w0;  wire [31:0] wq_mask_w0; wire wq_last_w0;
    reg         wr_done_w0;   reg wr_err_w0;
    wire        wq_valid_w1;  reg wq_ready_w1;  wire [31:0] wq_addr_w1;  wire [255:0] wq_data_w1;  wire [31:0] wq_mask_w1; wire wq_last_w1;
    reg         wr_done_w1;   reg wr_err_w1;
    reg         ack_valid;    reg [31:0] ack_len;
    wire [31:0] wr_ptr, rd_ptr, free_bytes;
    reg  [31:0] wd_limit;
    wire        head_commit_valid; wire [31:0] head_commit_addr, head_commit_len;
    wire        fault, progress, busy; wire [7:0] fault_code;

    eits_p10_tensor_writer #(.RING_SIZE(RING_SIZE_P)) dut (
        .clk(clk), .rst_n(rst_n),
        .tw_req_valid(tw_req_valid), .tw_req_ready(tw_req_ready), .tw_fmt(tw_fmt), .tw_region(tw_region),
        .tw_pixels(tw_pixels), .tw_th(tw_th), .tw_tw(tw_tw), .tw_ty(tw_ty), .tw_tx(tw_tx), .tw_H(tw_H), .tw_W(tw_W),
        .tw_C(tw_C), .tw_group(tw_group), .tw_lane_mask(tw_lane_mask), .tw_dst_base(tw_dst_base),
        .tw_claim_tag(tw_claim_tag), .tw_drain_tag_base(tw_drain_tag_base), .tw_id_lease(tw_id_lease),
        .tw_id_job(tw_id_job), .tw_id_corr(tw_id_corr), .tw_model(tw_model), .tw_frame_id(tw_frame_id),
        .tw_node(tw_node), .tw_hflags(tw_hflags),
        .tw_done_valid(tw_done_valid), .tw_done_ready(tw_done_ready),
        .tw_done_useful_bytes(tw_done_useful_bytes), .tw_done_error(tw_done_error),
        .drain_target(drain_target), .drain_lease(drain_lease), .drain_job(drain_job),
        .drain_bank_corr(drain_bank_corr), .drain_descriptor_tag(drain_descriptor_tag), .drain_valid(drain_valid),
        .drain_local_pixel(drain_local_pixel), .drain_tag(drain_tag), .drain_ready(drain_ready),
        .rsp_valid(rsp_valid_d), .rsp_ready(rsp_ready), .rsp_target(rsp_target), .rsp_lease(rsp_lease),
        .rsp_job(rsp_job), .rsp_bank_corr(rsp_bank_corr), .rsp_descriptor_tag(rsp_descriptor_tag),
        .rsp_tag(rsp_tag), .rsp_format(rsp_format), .rsp_lane_mask(rsp_lane_mask),
        .rsp_local_pixel(rsp_local_pixel), .rsp_global_pixel(rsp_global_pixel), .rsp_payload(rsp_payload),
        .wq_valid_w0(wq_valid_w0), .wq_ready_w0(wq_ready_w0), .wq_addr_w0(wq_addr_w0), .wq_data_w0(wq_data_w0),
        .wq_mask_w0(wq_mask_w0), .wq_last_w0(wq_last_w0), .wr_done_w0(wr_done_w0), .wr_err_w0(wr_err_w0),
        .wq_valid_w1(wq_valid_w1), .wq_ready_w1(wq_ready_w1), .wq_addr_w1(wq_addr_w1), .wq_data_w1(wq_data_w1),
        .wq_mask_w1(wq_mask_w1), .wq_last_w1(wq_last_w1), .wr_done_w1(wr_done_w1), .wr_err_w1(wr_err_w1),
        .ring_base(RING_BASE_P), .ack_valid(ack_valid), .ack_len(ack_len), .wr_ptr(wr_ptr), .rd_ptr(rd_ptr),
        .free_bytes(free_bytes), .wd_limit(wd_limit),
        .head_commit_valid(head_commit_valid), .head_commit_addr(head_commit_addr),
        .head_commit_len(head_commit_len),
        .fault(fault), .fault_code(fault_code), .progress(progress), .busy(busy)
    );

    // ------------------------------------------------------------------ output store (canonical, legacy shell)
    reg         ctl_valid;     reg [2:0] ctl_op;    reg [1:0] ctl_target;
    reg [31:0]  ctl_descriptor_tag, ctl_useful;     reg [334:0] ctl_descriptor;
    wire        ctl_ready, ctl_rsp_valid;           wire [2:0] ctl_rsp_op;  wire [1:0] ctl_rsp_target;
    wire [31:0] ctl_rsp_tag, ctl_rsp_bank_corr, ctl_rsp_descriptor_tag; wire [63:0] ctl_rsp_lease, ctl_rsp_job;
    reg [63:0]  bk_lease, bk_job;  reg [31:0] bk_corr;
    reg         write_valid;       reg [1:0] write_target; reg [31:0] write_descriptor_tag, write_tag;
    reg [7:0]   write_local_pixel; reg [15:0] write_global_pixel; reg [1:0] write_format; reg [11:0] write_lane_mask;
    reg [31:0]  write_context_tag, write_destination_tag; reg [383:0] write_value;
    wire        write_ready;
    wire        obs_W, obs_O, os_fault, os_empty;
    wire [15:0] os_phases;
    wire [1:0]  os_bank_phase;
    wire [7:0]  os_diag_code;
    wire        os_diag_valid;

    eits_output_store u_os (
        .clk(clk), .rst_n(rst_n), .guard_failed(1'b0), .guard_kill(1'b0),
        .ctl_valid(ctl_valid), .ctl_op(ctl_op), .ctl_target(ctl_target), .ctl_lease(bk_lease), .ctl_job(bk_job),
        .ctl_bank_corr(bk_corr), .ctl_tag(32'd0), .ctl_descriptor_tag(ctl_descriptor_tag),
        .ctl_descriptor(ctl_descriptor), .ctl_registry_valid(1'b1), .ctl_backend_done(1'b1),
        .ctl_backend_error(1'b0), .ctl_backend_useful_bytes(ctl_useful), .ctl_external_refs_zero(1'b1),
        .ctl_ready(ctl_ready), .ctl_rsp_ready(1'b1), .ctl_rsp_valid(ctl_rsp_valid), .ctl_rsp_op(ctl_rsp_op),
        .ctl_rsp_target(ctl_rsp_target), .ctl_rsp_tag(ctl_rsp_tag), .ctl_rsp_lease(ctl_rsp_lease),
        .ctl_rsp_job(ctl_rsp_job), .ctl_rsp_bank_corr(ctl_rsp_bank_corr),
        .ctl_rsp_descriptor_tag(ctl_rsp_descriptor_tag),
        .write_target(write_target), .write_lease(bk_lease), .write_job(bk_job), .write_bank_corr(bk_corr),
        .write_descriptor_tag(write_descriptor_tag), .write_valid(write_valid), .write_tag(write_tag),
        .write_local_pixel(write_local_pixel), .write_global_pixel(write_global_pixel),
        .write_format(write_format), .write_lane_mask(write_lane_mask), .write_context_tag(write_context_tag),
        .write_destination_tag(write_destination_tag), .write_value(write_value), .write_error(12'd0),
        .write_ready(write_ready),
        .drain_target(drain_target), .drain_lease(drain_lease), .drain_job(drain_job),
        .drain_bank_corr(drain_bank_corr), .drain_descriptor_tag(drain_descriptor_tag), .drain_valid(drain_valid),
        .drain_local_pixel(drain_local_pixel), .drain_tag(drain_tag), .drain_ready(drain_ready),
        .raw_write_target(2'd0), .raw_write_lease(64'd0), .raw_write_job(64'd0), .raw_write_bank_corr(32'd0),
        .raw_write_descriptor_tag(32'd0), .raw_write_valid(1'b0), .raw_write_tag(32'd0), .raw_write_unit(5'd0),
        .raw_write_row(10'd0), .raw_write_byte_enable(2'd0), .raw_write_data(16'd0), .raw_write_ready(),
        .raw_read_target(2'd0), .raw_read_lease(64'd0), .raw_read_job(64'd0), .raw_read_bank_corr(32'd0),
        .raw_read_descriptor_tag(32'd0), .raw_read_valid(1'b0), .raw_read_tag(32'd0), .raw_read_unit(5'd0),
        .raw_read_row(10'd0), .raw_read_ready(),
        .rsp_ready(rsp_ready), .rsp_valid(rsp_valid), .rsp_is_raw(), .rsp_target(rsp_target_s),
        .rsp_lease(rsp_lease), .rsp_job(rsp_job), .rsp_bank_corr(rsp_bank_corr),
        .rsp_descriptor_tag(rsp_descriptor_tag), .rsp_tag(rsp_tag), .rsp_format(rsp_format_s),
        .rsp_lane_mask(rsp_lane_mask_s), .rsp_local_pixel(rsp_local_pixel_s), .rsp_global_pixel(rsp_global_pixel),
        .rsp_context_tag(), .rsp_destination_tag(), .rsp_payload(rsp_payload), .rsp_raw_unit(), .rsp_raw_row(),
        .obs_W(obs_W), .obs_O(obs_O), .obs_local_sticky(), .obs_current_code(), .obs_record_origin(),
        .obs_record_available(), .obs_transaction_tag(), .obs_context_tag(), .obs_source_tag(),
        .obs_destination_tag(), .obs_lane_error(), .obs_target(), .obs_descriptor_tag(),
        .obs_descriptor_available(), .obs_expected_descriptor_tag(), .obs_expected_descriptor_available(),
        .candidate_ctl_ready(), .candidate_ctl_fire(), .candidate_write_ready(), .candidate_drain_ready(),
        .candidate_raw_write_ready(), .candidate_raw_read_ready(), .candidate_rsp_valid(),
        .candidate_fifo_pop(), .candidate_fifo_space(), .candidate_pending_push(), .candidate_write_fire(),
        .candidate_read_fire(), .candidate_write_is_raw(), .candidate_read_is_raw(),
        .candidate_write_target(), .candidate_read_target(), .candidate_native_a_ce(),
        .candidate_native_a_write_enable(), .candidate_native_a_row(), .candidate_native_a_byte_enable(),
        .candidate_native_a_write_data(), .candidate_native_b_ce(), .candidate_native_b_row(),
        .owner_bank_phase(os_bank_phase), .owner_lease(), .owner_job(), .owner_corr(),
        .owner_region_phases(os_phases), .owner_descriptor_tags(), .owner_typed_descriptors(),
        .owner_written(), .owner_issued(), .owner_acked(), .owner_read_refs(), .read_credits(),
        .empty(os_empty), .fault(os_fault), .diagnostic_valid(os_diag_valid), .diagnostic_code(os_diag_code),
        .diagnostic_tag(), .diagnostic_descriptor_tag()
    );

    // ------------------------------------------------------------------ DDR engine-master model (W0 tensor, W1 ring)
    integer w0_beats, w0_beats_job, w0_accepts, w0_outstanding_max, w0_q_head, w0_q_tail, w0_out, w0_last_due;
    integer w0_due [0:63];
    integer w1_beats, w1_q_head, w1_q_tail, w1_out, w1_last_due, w1_rb, w1_ri;
    integer w1_due [0:63];
    reg     w0_inject_noack, err_done, w0_busy_prev;
    integer w0_to_ref;
    reg [255:0] mline;
    integer li, bi2;

    always @(negedge clk) begin
        wq_ready_w0 <= pct(rdypct);
        wq_ready_w1 <= pct(rdypct);
    end

    always @(posedge clk) begin
        wr_done_w0 <= 1'b0;
        wr_done_w1 <= 1'b0;
        wr_err_w0  <= 1'b0;
        if (!rst_n) begin
            w0_q_head = 0; w0_q_tail = 0; w0_out = 0; w0_last_due = 0;
            w1_q_head = 0; w1_q_tail = 0; w1_out = 0; w1_last_due = 0; w1_rb = 0; w1_ri = 0;
        end else begin
            // ---- W0 acceptance
            if (wq_valid_w0 && wq_ready_w0) begin
                w0_accepts = w0_accepts + 1;
                check(wq_last_w0 === 1'b1, "W0 single-beat request (last=1)");
                check(^wq_addr_w0 !== 1'bx && ^wq_mask_w0 !== 1'bx, "W0 addr/mask known");
                check(wq_addr_w0[4:0] == 5'd0, "W0 address 32-byte aligned");
                check(wq_mask_w0 != 32'd0, "W0 no empty-mask beat");
                check(kind == 0, "W0 only used by S8 jobs");
                check(wq_addr_w0 >= membase_ && wq_addr_w0 < membase_ + 32 * memlines, "W0 address inside the window");
                if (wq_addr_w0 >= membase_ && wq_addr_w0 < membase_ + 32 * memlines) begin
                    li = (wq_addr_w0 - membase_) >> 5;
                    mline = mem_t[li];
                    for (bi2 = 0; bi2 < 32; bi2 = bi2 + 1)
                        if (wq_mask_w0[bi2]) begin
                            check(^wq_data_w0[8*bi2 +: 8] !== 1'bx, "W0 masked data byte known");
                            mline[8*bi2 +: 8] = wq_data_w0[8*bi2 +: 8];
                        end
                    mem_t[li] = mline;
                end
                if (inj_en && inj_sel == 7 && job_idx == 1 && w0_beats_job == 4 && !err_done) begin
                    wr_err_w0 <= 1'b1;
                    err_done = 1'b1;
                end
                w0_beats = w0_beats + 1;
                w0_beats_job = w0_beats_job + 1;
                w0_last_due = ((cyc + rndr(ackmin, ackmax)) > w0_last_due) ?
                              (cyc + rndr(ackmin, ackmax)) : w0_last_due + 1;
                w0_due[w0_q_tail % 64] = w0_last_due;
                w0_q_tail = w0_q_tail + 1;
                w0_out = w0_out + 1;
                if (w0_out > w0_outstanding_max) w0_outstanding_max = w0_out;
            end
            if (w0_q_head != w0_q_tail && cyc >= w0_due[w0_q_head % 64] && !w0_inject_noack) begin
                wr_done_w0 <= 1'b1;
                w0_q_head = w0_q_head + 1;
                w0_out = w0_out - 1;
            end
            check(w0_out <= 32, "W0 at most 32 unacknowledged requests");
            // reference of the writer's write-ack timeout: last acknowledge, or the moment writes became pending
            if ((wq_valid_w0 || w0_out != 0) && !w0_busy_prev) w0_to_ref = cyc;
            if (wr_done_w0) w0_to_ref = cyc;
            w0_busy_prev = wq_valid_w0 || (w0_out != 0);

            // ---- W1 acceptance (head ring)
            if (wq_valid_w1 && wq_ready_w1) begin
                check(wq_last_w1 === 1'b1, "W1 single-beat request (last=1)");
                check(wq_mask_w1 === 32'hFFFF_FFFF, "W1 mask all ones");
                check(kind == 1, "W1 only used by HEAD jobs");
                check(^wq_addr_w1 !== 1'bx && ^wq_data_w1 !== 1'bx, "W1 addr/data known");
                check(wq_addr_w1[4:0] == 5'd0, "W1 address 32-byte aligned");
                check(wq_addr_w1 >= RING_BASE_P && wq_addr_w1 < RING_BASE_P + RING_SIZE_P, "W1 address inside the ring");
                if (wq_addr_w1 >= RING_BASE_P && wq_addr_w1 < RING_BASE_P + RING_SIZE_P)
                    mem_r[(wq_addr_w1 - RING_BASE_P) >> 5] = wq_data_w1;
                // the last beat of a record is the head: only after every payload request was acknowledged
                w1_rb = w1_rb + 1;
                if (w1_rb == jw[w1_ri*J_WORDS + J_EXPLINES]) begin
                    check(w1_out == 0, "the head beat is accepted only after all payload requests were acknowledged");
                    w1_ri = w1_ri + 1; w1_rb = 0;
                end
                w1_beats = w1_beats + 1;
                w1_last_due = ((cyc + rndr(ackmin, ackmax)) > w1_last_due) ?
                              (cyc + rndr(ackmin, ackmax)) : w1_last_due + 1;
                w1_due[w1_q_tail % 64] = w1_last_due;
                w1_q_tail = w1_q_tail + 1;
                w1_out = w1_out + 1;
            end
            if (w1_q_head != w1_q_tail && cyc >= w1_due[w1_q_head % 64]) begin
                wr_done_w1 <= 1'b1;
                w1_q_head = w1_q_head + 1;
                w1_out = w1_out - 1;
            end
            check(w1_out <= 32, "W1 at most 32 unacknowledged requests");
        end
    end

    integer stray_n;
    always @(posedge clk) begin
        if (!rst_n) begin inj_stray <= 1'b0; stray_n <= 0; end
        else begin
            inj_stray <= 1'b0;
            if (inj_en && inj_sel == 14 && job_idx == 1 && !job_active && stray_n < 2) begin
                inj_stray <= 1'b1;
                stray_n <= stray_n + 1;
            end
        end
    end

    // ------------------------------------------------------------------ DUT output monitors
    integer wd_cnt_model, wd_max, fault_cyc, hb_count, n_resp_stall, n_resp, n_drain_hs, last_ack_cyc;
    reg     seen_fault;
    integer dl;
    always @(posedge clk) begin
        if (!rst_n) begin
            wd_cnt_model <= 0;
            seen_fault <= 1'b0;
            n_resp_job <= 0;
            inj_on <= 1'b0;
        end else begin
            check(^{fault, progress, busy, tw_req_ready, tw_done_valid, drain_valid, rsp_ready} !== 1'bx, "DUT control outputs known");
            if (fault && !seen_fault) begin
                seen_fault <= 1'b1;
                fault_cyc <= cyc;
            end
            if (tw_req_valid && tw_req_ready) n_resp_job <= 0;
            else if (rsp_valid && rsp_ready) n_resp_job <= n_resp_job + 1;
            inj_on <= (job_idx == 1) && job_active && (n_resp_job >= 3);
            // dead lanes of every response must be zero (the head funnel relies on it)
            if (rsp_valid && rsp_ready) begin
                n_resp = n_resp + 1;
                for (dl = 0; dl < 12; dl = dl + 1)
                    if (!rsp_lane_mask_s[dl]) check(rsp_payload[32*dl +: 32] === 32'd0, "store zeroes dead lanes");
            end
            if (rsp_valid && !rsp_ready) n_resp_stall = n_resp_stall + 1;
            if (drain_valid && drain_ready) n_drain_hs = n_drain_hs + 1;
            // CSR watchdog model: WATCHDOG cycles without engine progress while a job runs -> 0x04
            if (progress || (tw_req_valid && tw_req_ready) || (tw_done_valid && tw_done_ready) || !job_active || fault)
                wd_cnt_model <= 0;
            else wd_cnt_model <= wd_cnt_model + 1;
            if (job_active && !fault && wd_cnt_model >= wd_limit - 1 && wd_limit > 2) begin
                check(1'b0, "CSR watchdog (0x04) would have fired");
                wd_cnt_model <= 0;
            end
            if (progress && job_active && !tw_req_valid) hb_count <= hb_count + 1;
            if (job_active && !fault && wd_cnt_model > wd_max) wd_max <= wd_cnt_model;   // longest stretch without progress
            // the canonical store must never fault (except in the NEGCERT control)
            if (!neg_cert) begin
                check(!obs_W && !obs_O, "output store obs_W/obs_O stay low");
                check(!os_fault, "output store fault stays low");
            end
            // ring bookkeeping
            check(free_bytes === (RING_SIZE_P - (wr_ptr - rd_ptr)), "free_bytes = RING_SIZE - (wr_ptr - rd_ptr)");
            check((wr_ptr - rd_ptr) <= RING_SIZE_P, "ring never over-full");
        end
    end

    // ------------------------------------------------------------------ job metrics
    integer t_req, t_d0, t_done, t_seal_rsp, beats_at_req, t_lastrsp;
    integer perf_job_max;
    reg     first_hs;
    always @(posedge clk) begin
        if (rst_n && job_active && first_hs && drain_valid && drain_ready) begin
            t_d0 = cyc;
            first_hs = 1'b0;
        end
        if (rst_n && rsp_valid && rsp_ready) t_lastrsp = cyc;
    end

    // ------------------------------------------------------------------ ring ACK model + record checker (HEAD)
    integer rec_k, exp_line_off, ring_off, ack_wi, ack_ri, ack_total, commit_total;
    integer ack_len_q [0:MAXJ-1];
    integer ack_due_q [0:MAXJ-1];
    integer rl, rline_idx, rlines, rmis;
    reg [255:0] got_l;
    always @(posedge clk) begin
        if (rst_n && head_commit_valid) begin
            check(kind == 1, "commit only for HEAD jobs");
            rlines = jw[rec_k*J_WORDS + J_EXPLINES];
            check(w1_out == 0, "commit only after the head beat was acknowledged (no request outstanding)");
            check(head_commit_len == rlines * 32, "commit_len = 32 + padded payload");
            check(head_commit_addr == RING_BASE_P + (ring_off % RING_SIZE_P), "commit_addr = ring base + head offset");
            rmis = 0;
            for (rl = 0; rl < rlines; rl = rl + 1) begin
                rline_idx = ((ring_off / 32) + rl) % (RING_SIZE_P / 32);
                got_l = mem_r[rline_idx];
                if (got_l !== expring[exp_line_off + rl]) begin
                    rmis = rmis + 1;
                    if (rmis == 1 && errors < 20)
                        $display("TB_P10_TENSOR_WRITER: record %0d line %0d mismatch got %h exp %h", rec_k, rl, got_l, expring[exp_line_off + rl]);
                end
                if (logf != 0) $fdisplay(logf, "%h", got_l);
            end
            check(rmis == 0, "committed record equals the reference record (head + padded payload + CRC)");
            ack_len_q[ack_wi] = head_commit_len;
            ack_due_q[ack_wi] = noack_en ? 32'h7FFF_FFFF : (late_en ? cyc + wdlimit - 300 : cyc + rndr(0, ackdly));
            ack_wi = ack_wi + 1;
            ring_off = ring_off + head_commit_len;
            exp_line_off = exp_line_off + rlines;
            commit_total = commit_total + head_commit_len;
            rec_k = rec_k + 1;
        end
    end
    always @(negedge clk) begin
        if (!rst_n) begin
            ack_valid <= 1'b0;
            ack_len <= 32'd0;
        end else if (ack_valid) begin
            ack_valid <= 1'b0;
            ack_ri = ack_ri + 1;
        end else if (ack_ri < ack_wi && cyc >= ack_due_q[ack_ri]) begin
            ack_valid <= 1'b1;
            ack_len <= ack_len_q[ack_ri];
            ack_total = ack_total + ack_len_q[ack_ri];
            last_ack_cyc = cyc;
        end
    end

    // ------------------------------------------------------------------ BFM tasks
    task do_ctl;
        input [2:0]   op;
        input [1:0]   tgt;
        input [31:0]  dtag;
        input [334:0] desc;
        input [31:0]  useful;
        integer       guard;
        begin
            @(negedge clk);
            ctl_valid = 1'b1; ctl_op = op; ctl_target = tgt; ctl_descriptor_tag = dtag;
            ctl_descriptor = desc; ctl_useful = useful;
            guard = 0;
            @(posedge clk);
            while (!ctl_ready) begin
                @(posedge clk);
                guard = guard + 1;
                if (guard > 2000) begin
                    $display("TB_P10_TENSOR_WRITER: FAIL store control op %0d never accepted", op);
                    $fatal(1, "stuck");
                end
            end
            @(negedge clk);
            ctl_valid = 1'b0;
            guard = 0;
            @(posedge clk);
            while (!ctl_rsp_valid) begin
                @(posedge clk);
                guard = guard + 1;
                if (guard > 2000) begin
                    $display("TB_P10_TENSOR_WRITER: FAIL store control reply of op %0d missing", op);
                    $fatal(1, "stuck");
                end
            end
            check(ctl_rsp_op == op && ctl_rsp_target == tgt, "store control reply matches the op");
        end
    endtask

    function [334:0] job_desc;
        input integer j;
        integer k;
        reg [334:0] d;
        begin
            d = 335'd0;
            for (k = 0; k < 11; k = k + 1) d = d | ({303'd0, jw[j*J_WORDS + J_DESC0 + k]} << (32*k));
            job_desc = d;
        end
    endfunction

    // fill one claimed typed region through the store write port
    integer fi;
    reg [335:0] dsc_f;
    integer fj_g, fj_c, fj_h, fj_w, fj_ty, fj_tx, fj_tw, fj_px, fj_fmt, fy, fx, fl, fc, fidx;
    reg [31:0] fval;
    reg [11:0] fj_mask;
    task fill_job;
        input integer j;
        begin
            fj_g = jw[j*J_WORDS + J_GROUP]; fj_c = jw[j*J_WORDS + J_C]; fj_h = jw[j*J_WORDS + J_H];
            fj_w = jw[j*J_WORDS + J_W]; fj_ty = jw[j*J_WORDS + J_TY]; fj_tx = jw[j*J_WORDS + J_TX];
            fj_tw = jw[j*J_WORDS + J_TW]; fj_px = jw[j*J_WORDS + J_PIXELS]; fj_fmt = jw[j*J_WORDS + J_FMT];
            fj_mask = jw[j*J_WORDS + J_MASK];
            dsc_f = {1'b0, job_desc(j)};
            fi = 0;
            while (fi < fj_px) begin
                @(negedge clk);
                if (pct(fillpct)) begin
                    fy = fi / fj_tw; fx = fi % fj_tw;
                    write_value = 384'd0;
                    for (fl = 0; fl < 12; fl = fl + 1) begin
                        fc = 12 * fj_g + fl;
                        fidx = (fc * fj_h + fj_ty + fy) * fj_w + fj_tx + fx;
                        if (fj_mask[fl]) begin
                            if (fj_fmt == 0) fval = {{24{src8[fidx][7]}}, src8[fidx]};
                            else             fval = src32[fidx];
                            write_value[32*fl +: 32] = fval;
                        end
                    end
                    write_valid = 1'b1;
                    write_target = {1'b0, j[0]};
                    write_descriptor_tag = jw[j*J_WORDS + J_CLAIM];
                    write_tag = 32'hA000_0000 + fi;
                    write_local_pixel = fi;
                    write_global_pixel = (fj_ty + fy) * fj_w + fj_tx + fx;
                    write_format = fj_fmt;
                    write_lane_mask = fj_mask;
                    write_context_tag = dsc_f[270:239];
                    write_destination_tag = dsc_f[302:271];
                    @(posedge clk);
                    if (write_ready) fi = fi + 1;
                end else begin
                    write_valid = 1'b0;
                end
            end
            @(negedge clk);
            write_valid = 1'b0;
        end
    endtask

    task scramble_job_inputs;
        begin
            tw_fmt = ~tw_fmt; tw_region = ~tw_region; tw_pixels = rnd32(0); tw_th = rnd32(0); tw_tw = rnd32(0);
            tw_ty = rnd32(0); tw_tx = rnd32(0); tw_H = rnd32(0); tw_W = rnd32(0); tw_C = rnd32(0);
            tw_group = rnd32(0); tw_lane_mask = rnd32(0); tw_dst_base = rnd32(0); tw_claim_tag = rnd32(0);
            tw_drain_tag_base = rnd32(0); tw_id_lease = {rnd32(0), rnd32(0)}; tw_id_job = {rnd32(0), rnd32(0)};
            tw_id_corr = rnd32(0); tw_model = rnd32(0); tw_frame_id = rnd32(0); tw_node = rnd32(0);
            tw_hflags = rnd32(0);
        end
    endtask

    // present the job and wait for the handshake (the payload is scrambled afterwards: the DUT must have captured it)
    task start_tw_job;
        input integer j;
        integer guard, bi;
        begin
            bi = j * J_WORDS;
            @(negedge clk);
            tw_req_valid = 1'b1;
            tw_fmt = jw[bi + J_FMT]; tw_region = j[0];
            tw_pixels = jw[bi + J_PIXELS]; tw_th = jw[bi + J_TH]; tw_tw = jw[bi + J_TW];
            tw_ty = jw[bi + J_TY]; tw_tx = jw[bi + J_TX]; tw_H = jw[bi + J_H]; tw_W = jw[bi + J_W];
            tw_C = jw[bi + J_C]; tw_group = jw[bi + J_GROUP]; tw_lane_mask = jw[bi + J_MASK];
            tw_dst_base = jw[bi + J_BASE]; tw_claim_tag = jw[bi + J_CLAIM]; tw_drain_tag_base = jw[bi + J_DRAIN];
            tw_id_lease = bk_lease; tw_id_job = bk_job; tw_id_corr = bk_corr;
            tw_model = jw[bi + J_MODEL]; tw_frame_id = jw[bi + J_FRAME]; tw_node = jw[bi + J_NODE];
            tw_hflags = jw[bi + J_HFLAGS];
            if (inj_en && inj_sel == 5 && j == 1) tw_th = (tw_th > 4'd1) ? tw_th - 4'd1 : tw_th + 4'd1;   // th*tw != pixels only
            if (inj_en && inj_sel == 6 && j == 1) tw_lane_mask = 12'h0F0;                           // non-prefix mask only
            if (inj_en && inj_sel == 9 && j == 1) tw_group = 4'd11;                                 // group > 10 only
            if (inj_en && inj_sel == 10 && j == 1) tw_H = 16'd0;                                    // H == 0 only
            if (inj_en && inj_sel == 11 && j == 1) tw_W = 16'd0;                                    // W == 0 only
            if (inj_en && inj_sel == 12 && j == 1) begin tw_tw = 5'd17; tw_th = 4'd1; tw_pixels = 9'd17; end   // tw > 16 only
            if (inj_en && inj_sel == 13 && j == 1) begin tw_tw = 5'd1; tw_th = 4'd9; tw_pixels = 9'd9; end     // th > 8 only
            beats_at_req = w0_beats; w0_beats_job = 0;
            t_req = cyc + 1; first_hs = 1'b1; job_active = 1'b1;
            guard = 0;
            @(posedge clk);
            while (!tw_req_ready) begin
                @(posedge clk);
                guard = guard + 1;
                if (guard > 2000) begin
                    $display("TB_P10_TENSOR_WRITER: FAIL tw_req never accepted (job %0d)", j);
                    $fatal(1, "stuck");
                end
            end
            @(negedge clk);
            tw_req_valid = 1'b0;
            scramble_job_inputs;
        end
    endtask

    reg  bail;
    task wait_tw_done;
        input integer j;
        integer guard;
        begin
            guard = 0; bail = 1'b0;
            tw_done_ready = 1'b0;
            @(posedge clk);
            while (!(tw_done_valid && tw_done_ready) && !bail) begin
                @(negedge clk);
                tw_done_ready = pct(poppct);
                @(posedge clk);
                guard = guard + 1;
                if (guard > 400000) begin
                    $display("TB_P10_TENSOR_WRITER: FAIL tw_done never raised (job %0d)", j);
                    $fatal(1, "timeout");
                end
                if (fault) begin
                    bail = 1'b1;
                    if (!(inj_en || noack_en)) begin
                        $display("TB_P10_TENSOR_WRITER: FAIL DUT fault code 0x%02h at job %0d", fault_code, j);
                        errors = errors + 1;
                    end
                end
            end
            t_done = cyc;
            @(negedge clk);
            tw_done_ready = 1'b0;
            job_active = 1'b0;
        end
    endtask

    // ------------------------------------------------------------------ memory init / image check
    function [7:0] poison;
        input [31:0] a;
        begin poison = a[7:0] ^ a[15:8] ^ 8'hA5; end
    endfunction

    task init_mem;
        integer q, b;
        reg [255:0] ln;
        begin
            for (q = 0; q < memlines; q = q + 1) begin
                for (b = 0; b < 32; b = b + 1) ln[8*b +: 8] = poison(membase_ + 32*q + b);
                mem_t[q] = ln;
            end
            for (q = 0; q < RING_SIZE_P/32; q = q + 1) begin
                for (b = 0; b < 32; b = b + 1) ln[8*b +: 8] = 8'hEE;
                mem_r[q] = ln;
            end
        end
    endtask

    integer cmp_mis, cmp_first;
    reg [7:0] cb_got, cb_exp;
    task check_image;
        integer q, b;
        reg [31:0] a;
        begin
            cmp_mis = 0; cmp_first = -1;
            for (q = 0; q < memlines; q = q + 1)
                for (b = 0; b < 32; b = b + 1) begin
                    a = membase_ + 32*q + b;
                    cb_got = mem_t[q][8*b +: 8];
                    if (a >= base_ && a < base_ + elems) cb_exp = src8[a - base_];
                    else cb_exp = poison(a);
                    if (cb_got !== cb_exp) begin
                        cmp_mis = cmp_mis + 1;
                        if (cmp_first < 0) begin
                            cmp_first = a - base_;
                            $display("TB_P10_TENSOR_WRITER: IMAGE MISMATCH first at c=%0d y=%0d x=%0d (offset %0d from the tensor base) got %02h exp %02h",
                                     (a - base_) / (H_*W_), ((a - base_) % (H_*W_)) / W_, (a - base_) % W_, a - base_, cb_got, cb_exp);
                        end
                    end
                end
            check(cmp_mis == 0, "DDR image equals the expected image (tensor bytes and untouched background)");
            if (cmp_mis != 0) $display("TB_P10_TENSOR_WRITER: %0d bytes differ in the window", cmp_mis);
        end
    endtask

    // ------------------------------------------------------------------ the two BFM processes
    integer claimed, filled, exp_beats_j;
    reg     flow_done, early;
    reg [31:0] useful_cert, useful_exp;

    task retirer;
        integer j, r;
        reg [334:0] dsc;
        begin
            job_idx = 0; early = 1'b0;
            do_ctl(3'd0, 2'd0, 32'd0, 335'd0, 32'd0);                         // BANK_BIND
            dsc = job_desc(0);
            do_ctl(3'd1, 2'd0, jw[0*J_WORDS + J_CLAIM], dsc, 32'd0);          // CLAIM region 0
            claimed = 1;
            if (njobs > 1) begin
                dsc = job_desc(1);
                do_ctl(3'd1, 2'd1, jw[1*J_WORDS + J_CLAIM], dsc, 32'd0);      // CLAIM region 1
                claimed = 2;
            end
            for (j = 0; j < njobs && !early; j = j + 1) begin
                job_idx = j;
                wait (filled > j);
                r = j % 2;
                do_ctl(3'd2, r[1:0], jw[j*J_WORDS + J_CLAIM], job_desc(j), 32'd0);   // SEAL
                t_seal_rsp = cyc;
                start_tw_job(j);
                wait_tw_done(j);
                if (fault) early = 1'b1;
                if (!early) begin
                    useful_cert = tw_done_useful_bytes;
                    useful_exp = jw[j*J_WORDS + J_EXPUSEFUL];
                    check(useful_cert == useful_exp, "certificate useful_bytes equals pixels*lanes(*4)");
                    check(!tw_done_error, "tw_done_error low");
                    check(!drain_valid, "drain_valid low at tw_done (store RELEASE precondition)");
                    check(os_phases[4*r +: 4] == 4'd6, "region reached WAIT_DDR before tw_done");
                    if (jw[j*J_WORDS + J_FMT] == 0) begin
                        check(w0_beats - beats_at_req == jw[j*J_WORDS + J_EXPBEATS], "write beats of the job equal the expected beat count (no extra beats)");
                        check(w0_out == 0, "all write requests acknowledged at tw_done");
                    end
                    if (verbose)
                        $display("TW-JOB %0d px=%0d tw=%0d th=%0d g=%0d fmt=%0d beats=%0d req->d0=%0d d0->lastrsp=%0d lastrsp->done=%0d total=%0d",
                                 j, jw[j*J_WORDS + J_PIXELS], jw[j*J_WORDS + J_TW], jw[j*J_WORDS + J_TH], jw[j*J_WORDS + J_GROUP],
                                 jw[j*J_WORDS + J_FMT], w0_beats - beats_at_req, t_d0 - t_req, t_lastrsp - t_d0, t_done - t_lastrsp, t_done - t_req);
                    if (perf_en && jw[j*J_WORDS + J_PIXELS] == 128 && jw[j*J_WORDS + J_TW] == 16 && jw[j*J_WORDS + J_FMT] == 0)
                        check((t_lastrsp - t_d0) <= 132, "PERF 1 pixel/cycle: a 128-pixel drain takes <= 132 cycles");
                    if (perf_en && jw[j*J_WORDS + J_FMT] == 0) begin
                        exp_beats_j = jw[j*J_WORDS + J_EXPBEATS];
                        check((t_done - t_req) <= ((jw[j*J_WORDS + J_PIXELS] > exp_beats_j ? jw[j*J_WORDS + J_PIXELS] : exp_beats_j) + 24 + ackmax),
                              "PERF job time <= max(pixels, beats) + 24 + ack latency");
                    end
                    if (t_done - t_req > perf_job_max) perf_job_max = t_done - t_req;
                    if (neg_cert) begin
                        // a wrong certificate: the store latches its sticky fault and never accepts the op
                        @(negedge clk);
                        ctl_valid = 1'b1; ctl_op = 3'd3; ctl_target = r[1:0]; ctl_descriptor_tag = jw[j*J_WORDS + J_CLAIM];
                        ctl_descriptor = job_desc(j); ctl_useful = useful_cert + 1;
                        repeat (8) @(posedge clk);
                        @(negedge clk);
                        ctl_valid = 1'b0;
                        check(os_fault === 1'b1, "NEGCERT: the store rejects a wrong certificate with its sticky fault");
                        check(os_diag_valid === 1'b1 && os_diag_code == 8'd11, "NEGCERT: store diagnostic code 11 (certificate)");
                        early = 1'b1;
                    end else
                        do_ctl(3'd3, r[1:0], jw[j*J_WORDS + J_CLAIM], job_desc(j), useful_cert);                           // RETIRE
                end
                if (!early) begin
                    do_ctl(3'd4, r[1:0], jw[j*J_WORDS + J_CLAIM], job_desc(j), 32'd0);                    // RELEASE
                    if (j + 2 < njobs) begin
                        do_ctl(3'd1, r[1:0], jw[(j+2)*J_WORDS + J_CLAIM], job_desc(j+2), 32'd0);          // CLAIM j+2
                        claimed = j + 3;
                    end
                end
            end
            if (!early) do_ctl(3'd7, 2'd0, 32'd0, 335'd0, 32'd0);              // BANK_RELEASE
            flow_done = 1'b1;
        end
    endtask

    task filler;
        integer j;
        begin
            for (j = 0; j < njobs; j = j + 1) begin
                wait (claimed > j);
                fill_job(j);
                filled = j + 1;
            end
        end
    endtask

    // ------------------------------------------------------------------ one case (vectors, optional abort run, flow, final checks)
    integer total_cycles, t0, sup;
    integer pass_cases, sum_jobs, sum_beats, sum_w1, sum_cycles, ncases, ci;
    reg [8*400-1:0] cname [0:3];
    reg [8*400-1:0] cn_s;
    task run_case;
        input integer first;
        begin
            // per-case state
            w0_beats = 0; w0_beats_job = 0; w0_accepts = 0; w0_outstanding_max = 0; w1_beats = 0; perf_job_max = 0;
            claimed = 0; filled = 0; flow_done = 1'b0; early = 1'b0; job_active = 1'b0; job_idx = 0; err_done = 1'b0;
            rec_k = 0; exp_line_off = 0; commit_total = 0; w1_rb = 0; w1_ri = 0;
            if (first != 0) begin ring_off = 0; ack_wi = 0; ack_ri = 0; ack_total = 0; end
            // vectors
            $sformat(fn, "%0s/%0s.cfg.hex", vecdir, casename);
            for (tmp_i = 0; tmp_i < 32; tmp_i = tmp_i + 1) cfg[tmp_i] = 32'hxxxx_xxxx;
            $readmemh(fn, cfg);
            if (cfg[CFG_MAGIC] !== 32'h5457_5F31) begin
                $display("TB_P10_TENSOR_WRITER: FAIL cannot read %0s (case header missing or wrong magic)", fn);
                $fatal(1, "missing vector file");
            end
            njobs = cfg[CFG_NJOBS]; kind = cfg[CFG_KIND]; C_ = cfg[CFG_C]; H_ = cfg[CFG_H]; W_ = cfg[CFG_W];
            base_ = cfg[CFG_BASE]; membase_ = cfg[CFG_MEMBASE]; memlines = cfg[CFG_MEMLINES]; elems = cfg[CFG_ELEMS];
            totbeats = cfg[CFG_TOTBEATS];
            bk_lease = {cfg[CFG_LEASE_HI], cfg[CFG_LEASE_LO]}; bk_job = {cfg[CFG_JOB_HI], cfg[CFG_JOB_LO]}; bk_corr = cfg[CFG_CORR];
            if (njobs < 1 || njobs > MAXJ || memlines > 32768 || elems > 786432 ||
                (kind == 1 && cfg[CFG_RINGSIZE] != RING_SIZE_P)) begin
                $display("TB_P10_TENSOR_WRITER: FAIL case %0s outside the TB limits (jobs %0d lines %0d elems %0d ring %0d first %0d)",
                         casename, njobs, memlines, elems, cfg[CFG_RINGSIZE], first);
                $fatal(1, "case limits");
            end
            $sformat(fn, "%0s/%0s.jobs.hex", vecdir, casename);
            $readmemh(fn, jw, 0, njobs*J_WORDS - 1);
            if (^jw[(njobs-1)*J_WORDS + J_PIXELS] === 1'bx) begin
                $display("TB_P10_TENSOR_WRITER: FAIL job file %0s incomplete", fn);
                $fatal(1, "missing vector file");
            end
            $sformat(fn, "%0s/%0s.src.hex", vecdir, casename);
            if (kind == 0) begin
                $readmemh(fn, src8, 0, elems - 1);
                if (^src8[elems-1] === 1'bx) begin
                    $display("TB_P10_TENSOR_WRITER: FAIL source file %0s incomplete", fn);
                    $fatal(1, "missing vector file");
                end
            end else begin
                $readmemh(fn, src32, 0, elems - 1);
                if (^src32[elems-1] === 1'bx) begin
                    $display("TB_P10_TENSOR_WRITER: FAIL source file %0s incomplete", fn);
                    $fatal(1, "missing vector file");
                end
                $sformat(fn, "%0s/%0s.ring.hex", vecdir, casename);
                $readmemh(fn, expring, 0, cfg[CFG_RINGLINES] - 1);
                if (^expring[cfg[CFG_RINGLINES]-1] === 1'bx) begin
                    $display("TB_P10_TENSOR_WRITER: FAIL ring reference %0s incomplete", fn);
                    $fatal(1, "missing vector file");
                end
                if (outdir != "") begin
                    $sformat(logname, "%0s/%0s.ringlog.hex", outdir, casename);
                    logf = $fopen(logname, "w");
                end
            end
            init_mem;
            // ---------------------------------------------------------- optional abort run (dp reset in any state)
            if (rstat >= 0 && first != 0) begin
                job_idx = 0;
                do_ctl(3'd0, 2'd0, 32'd0, 335'd0, 32'd0);
                do_ctl(3'd1, 2'd0, jw[0*J_WORDS + J_CLAIM], job_desc(0), 32'd0);
                fill_job(0);
                do_ctl(3'd2, 2'd0, jw[0*J_WORDS + J_CLAIM], job_desc(0), 32'd0);
                start_tw_job(0);
                repeat (rstat) @(posedge clk);
                @(negedge clk); rst_n = 1'b0; job_active = 1'b0;
                repeat (5) @(posedge clk);
                @(negedge clk); rst_n = 1'b1;
                repeat (4) @(posedge clk);
                check(!fault && !busy, "after the dp reset the writer is idle and fault free");
                check(tw_req_ready === 1'b1, "after the dp reset the writer accepts a job");
                init_mem;
                w0_beats = 0; w1_beats = 0; w0_accepts = 0; rec_k = 0; exp_line_off = 0; ring_off = 0; ack_wi = 0; ack_ri = 0;
                commit_total = 0; w0_inject_noack = 1'b0; w1_rb = 0; w1_ri = 0;
            end
            // ---------------------------------------------------------- the case
            t0 = cyc;
            w0_inject_noack = 1'b0;
            fork
                retirer;
                filler;
            join_none
            sup = 0;
            while (!flow_done) begin
                @(posedge clk);
                sup = sup + 1;
                if (inj_en && inj_sel == 8 && job_idx >= 1) w0_inject_noack = 1'b1;
                if (sup > 4000000) begin
                    $display("TB_P10_TENSOR_WRITER: FAIL global timeout case %0s (job %0d)", casename, job_idx);
                    $fatal(1, "timeout");
                end
                if ((inj_en || noack_en) && fault) begin
                    repeat (8) @(posedge clk);
                    flow_done = 1'b1;
                end
            end
            repeat (20) @(posedge clk);
            total_cycles = cyc - t0;
            // ---------------------------------------------------------- final checks of the case
            if (inj_en) begin
                check(fault === 1'b1, "INJ: the DUT raised a fault");
                if ((inj_sel >= 1 && inj_sel <= 4) || inj_sel == 14) check(fault_code == 8'h0B, "INJ: fault code 0x0B");
                if (inj_sel == 5 || inj_sel == 6 || (inj_sel >= 9 && inj_sel <= 13)) check(fault_code == 8'h02, "INJ: fault code 0x02");
                if (inj_sel == 7 || inj_sel == 8) check(fault_code == 8'h07, "INJ: fault code 0x07");
                if (inj_sel == 7) check((fault_cyc - t_req) < 600, "INJ: wr_err reported within the job");
                if (inj_sel == 8) check((fault_cyc - w0_to_ref) >= 1024 && (fault_cyc - w0_to_ref) <= 1024 + 40,
                                        "INJ: no write ack -> FAULT 0x07 at DMA_TIMEOUT (1024) cycles after the last ack / first request");
                check(!tw_done_valid || fault, "INJ: no tw_done after the fault");
            end else if (noack_en) begin
                check(fault === 1'b1 && fault_code == 8'h08, "NOACK: FAULT 0x08 at wd_limit (ring full, no ACK)");
                check(hb_count >= (wdlimit / 64) - 3, "NOACK: heartbeat progress pulses while waiting");
                check(wd_max <= 70, "NOACK: no stretch longer than 70 cycles without a progress pulse (heartbeat every 64 cycles in the ring wait)");
            end else if (neg_cert) begin
                // verdict taken in the retirer
            end else begin
                check(fault === 1'b0, "DUT fault stays low");
                check(filled == njobs, "all jobs filled");
                if (kind == 0) begin
                    check_image;
                    check(w0_beats == totbeats, "total write beats equal the expected total");
                    check(w1_beats == 0, "no W1 traffic for S8");
                end else begin
                    check(rec_k == njobs, "one committed record per command");
                    check(commit_total == cfg[CFG_RINGLINES] * 32, "committed bytes = reference ring bytes");
                    check(w0_beats == 0, "no W0 traffic for HEAD");
                    check(wr_ptr == ring_off, "wr_ptr = total committed bytes (cumulative over the chained head cases)");
                    repeat ((late_en ? wdlimit : ackdly) + 400) @(posedge clk);    // let the ACK model drain: the ring is empty again
                    check(rd_ptr == wr_ptr, "all records acknowledged (rd_ptr == wr_ptr)");
                    if (late_en) check(wd_max <= 70, "LATE: no stretch longer than 70 cycles without a progress pulse (heartbeat in the ring wait)");
                    if (logf != 0) $fclose(logf);
                end
                check(!obs_W && !obs_O && !os_fault, "store clean at the end");
                check(w0_out == 0 && w1_out == 0, "no unacknowledged write requests at the end");
            end
            pass_cases = pass_cases + 1;
            sum_jobs = sum_jobs + njobs; sum_beats = sum_beats + w0_beats; sum_w1 = sum_w1 + w1_beats;
            sum_cycles = sum_cycles + total_cycles;
            if (errors == 0 && verbose)
                $display("TB_P10_TENSOR_WRITER: case %0s ok jobs=%0d beats=%0d w1beats=%0d cycles=%0d", casename, njobs, w0_beats, w1_beats, total_cycles);
        end
    endtask

    // ------------------------------------------------------------------ main
    initial begin : main
        // defaults
        seed_i = 20261111; rdypct = 60; ackmin = 3; ackmax = 24; fillpct = 85; poppct = 70; ackdly = 60; rstat = -1;
        wdlimit = 4096; perf_en = 1'b0; noack_en = 1'b0; late_en = 1'b0; neg_cert = 1'b0; inj_en = 1'b0;
        inj_sel = 0; verbose = 1'b0; logf = 0; pass_cases = 0; sum_jobs = 0; sum_beats = 0; sum_w1 = 0; sum_cycles = 0;
        w0_beats = 0; w0_beats_job = 0; w0_accepts = 0; w0_outstanding_max = 0; w1_beats = 0;
        w0_inject_noack = 1'b0; err_done = 1'b0; w0_busy_prev = 1'b0; w0_to_ref = 0; n_resp_stall = 0; n_resp = 0; n_drain_hs = 0; hb_count = 0; wd_max = 0;
        perf_job_max = 0; claimed = 0; filled = 0; flow_done = 1'b0; early = 1'b0; job_active = 1'b0; job_idx = 0;
        rec_k = 0; exp_line_off = 0; ring_off = 0; ack_wi = 0; ack_ri = 0; ack_total = 0; commit_total = 0; last_ack_cyc = 0;
        n_resp_job = 0; inj_on = 1'b0; first_hs = 1'b0; fault_cyc = 0; seen_fault = 1'b0; t_d0 = 0; t_lastrsp = 0;
        tw_req_valid = 1'b0; tw_done_ready = 1'b0; ctl_valid = 1'b0; write_valid = 1'b0; ack_valid = 1'b0; ack_len = 32'd0;
        wr_err_w0 = 1'b0; wr_err_w1 = 1'b0; wr_done_w0 = 1'b0; wr_done_w1 = 1'b0;
        wq_ready_w0 = 1'b0; wq_ready_w1 = 1'b0;
        ctl_op = 3'd0; ctl_target = 2'd0; ctl_descriptor_tag = 32'd0; ctl_descriptor = 335'd0; ctl_useful = 32'd0;
        write_target = 2'd0; write_descriptor_tag = 32'd0; write_tag = 32'd0; write_local_pixel = 8'd0;
        write_global_pixel = 16'd0; write_format = 2'd0; write_lane_mask = 12'd0; write_context_tag = 32'd0;
        write_destination_tag = 32'd0; write_value = 384'd0;
        tw_fmt = 1'b0; tw_region = 1'b0; tw_pixels = 9'd0; tw_th = 4'd0; tw_tw = 5'd0; tw_ty = 16'd0; tw_tx = 16'd0;
        tw_H = 16'd0; tw_W = 16'd0; tw_C = 8'd0; tw_group = 4'd0; tw_lane_mask = 12'd0; tw_dst_base = 32'd0;
        tw_claim_tag = 32'd0; tw_drain_tag_base = 32'd0; tw_id_lease = 64'd0; tw_id_job = 64'd0; tw_id_corr = 32'd0;
        tw_model = 2'd0; tw_frame_id = 16'd0; tw_node = 8'd0; tw_hflags = 8'd0;
        // plusargs
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_TENSOR_WRITER: FAIL missing +VECDIR");
            $fatal(1, "missing +VECDIR");
        end
        ncases = 0;
        if (!$value$plusargs("CASE=%s", cn_s)) begin
            $display("TB_P10_TENSOR_WRITER: FAIL missing +CASE");
            $fatal(1, "missing +CASE");
        end
        cname[0] = cn_s; ncases = 1;
        if ($value$plusargs("CASE2=%s", cn_s)) begin cname[1] = cn_s; ncases = 2; end
        if (ncases == 2 && $value$plusargs("CASE3=%s", cn_s)) begin cname[2] = cn_s; ncases = 3; end
        if (ncases == 3 && $value$plusargs("CASE4=%s", cn_s)) begin cname[3] = cn_s; ncases = 4; end
        if ($value$plusargs("SEED=%d", tmp_i))   seed_i = tmp_i;
        if ($value$plusargs("RDYPCT=%d", tmp_i)) rdypct = tmp_i;
        if ($value$plusargs("ACKMIN=%d", tmp_i)) ackmin = tmp_i;
        if ($value$plusargs("ACKMAX=%d", tmp_i)) ackmax = tmp_i;
        if ($value$plusargs("FILLPCT=%d", tmp_i)) fillpct = tmp_i;
        if ($value$plusargs("POPPCT=%d", tmp_i)) poppct = tmp_i;
        if ($value$plusargs("ACKDLY=%d", tmp_i)) ackdly = tmp_i;
        if ($value$plusargs("RSTAT=%d", tmp_i))  rstat = tmp_i;
        if ($value$plusargs("WDLIMIT=%d", tmp_i)) wdlimit = tmp_i;
        perf_en = $test$plusargs("PERF");
        verbose = $test$plusargs("VERBOSE");
        neg_cert = $test$plusargs("NEGCERT");
        if ($value$plusargs("MODE=%s", mode_s)) begin
            if (mode_s == "noack") noack_en = 1'b1;
            if (mode_s == "late") late_en = 1'b1;
        end
        if ($value$plusargs("INJ=%s", inj_s)) begin
            inj_en = 1'b1;
            if (inj_s == "mask")    inj_sel = 1;
            if (inj_s == "pixel")   inj_sel = 2;
            if (inj_s == "target")  inj_sel = 3;
            if (inj_s == "format")  inj_sel = 4;
            if (inj_s == "shape")   inj_sel = 5;
            if (inj_s == "shape2")  inj_sel = 6;
            if (inj_s == "wrerr")   inj_sel = 7;
            if (inj_s == "nowdone") inj_sel = 8;
            if (inj_s == "shape3")  inj_sel = 9;
            if (inj_s == "shape4")  inj_sel = 10;
            if (inj_s == "shape5")  inj_sel = 11;
            if (inj_s == "shape6")  inj_sel = 12;
            if (inj_s == "shape7")  inj_sel = 13;
            if (inj_s == "stray")   inj_sel = 14;
            if (inj_sel == 0) begin
                $display("TB_P10_TENSOR_WRITER: FAIL unknown +INJ=%0s", inj_s);
                $fatal(1, "bad INJ");
            end
        end
        rs = seed_i;
        if (rs == 0) rs = 32'h2026_1111;
        wd_limit = wdlimit;
        if (!$value$plusargs("OUTDIR=%s", outdir)) outdir = "";
        casename = cname[0];
        // reset
        rst_n = 1'b0;
        repeat (6) @(posedge clk);
        @(negedge clk); rst_n = 1'b1;
        repeat (4) @(posedge clk);
        for (ci = 0; ci < ncases; ci = ci + 1) begin
            casename = cname[ci];
            run_case(ci == 0);
        end
        if (errors == 0)
            $display("TB_P10_TENSOR_WRITER: PASS case=%0s checks=%0d errors=0 cases=%0d jobs=%0d beats=%0d w1beats=%0d cycles=%0d maxjob=%0d outst=%0d resp_stall=%0d pgap=%0d",
                     cname[0], checks, pass_cases, sum_jobs, sum_beats, sum_w1, sum_cycles, perf_job_max, w0_outstanding_max, n_resp_stall, wd_max);
        else begin
            $display("TB_P10_TENSOR_WRITER: FAIL case=%0s checks=%0d errors=%0d", cname[0], checks, errors);
            $fatal(1, "errors");
        end
        $finish;
    end
endmodule
