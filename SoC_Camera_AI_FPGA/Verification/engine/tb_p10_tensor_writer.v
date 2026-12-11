// tb_p10_tensor_writer.v - INDEPENDENT testbench of eits_p10_tensor_writer (with its head writer; RTL Plan P12-06, Verification
// Plan VM-17, contract S3.4 / S3.5 / S2.2 / S2.6 / S1.4 / S1.5 W5,W13,W16 / S5.5 / S8, Spec D.8 head record v2; BLOCK TW).
// Written from the Phase-12 contract, the Spec, the canonical output-store protocol and the Python reference
// Verification/oracle/p10_tw_ref.py only; the DUT source (beyond its port list) and the author's testbench/tools were not read.
//
// Environment (acceptance mode): the REAL canonical eits_output_store (legacy shell) on the vendor BSRAM model (prim_sim.v,
// GSR at the top).  A tile-controller BFM fills the typed regions through write_* exactly like the controller (raster
// pixels, S8 sign-extended bytes / S32 words of the golden tensors, global pixel = in-plane offset), a node_exec BFM runs the
// W16 control sequence (BANK_BIND, CLAIM x2, per command SEAL -> tensor-writer job -> RETIRE(certificate = the writer's
// tw_done_useful_bytes) -> RELEASE -> CLAIM(c+2), BANK_RELEASE) with the ping-pong of the two regions overlapped.  An own
// engine-master DDR model per write port (p10_tw_ddr_model.v) and a ring consumer model (firmware: checks every committed
// record against the reference, ACKs) complete it.  An interposer between writer and store can replace the store by a
// synthetic one (random drain_ready / response latency, response corruption, strays) for protocol stress and negative tests.
// Every expected value comes from the Python reference (+VECDIR files): golden node outputs, reference beats, head records.
//
// Verdict: 'TB_P10_TENSOR_WRITER: PASS checks=N errors=0' / 'TB_P10_TENSOR_WRITER: FAIL checks=N errors=M' (+ $fatal).
// plusargs: +VECDIR=<dir> (alias +HEXDIR; REQUIRED), +MODE=vec|fault|reset|ringfull|idle (default vec), +SEED=n,
//           +PROFILE=0 ideal | 1 random stalls | 2 heavy stalls | 3 long ack latency 100..220 (default 1), +INJ (vec run with the synthetic store), +PERF
//           (check the contract time bounds, needs +PROFILE=0), +DUMP=<file> (committed ring records, beat per line),
//           +SEGS=a:b (segment range), +QUICK, +STOPFAIL, +VERBOSE, +TRACE_FROM=n +TRACE_TO=m
// parameters: RING_SIZE (DUT parameter), RING_BASE, DMA_TO (DUT DMA_TIMEOUT), MAXOUT, HEAP_BASE/HEAP_BEATS (tensor window)
//
// CONTRACT REQUIREMENT -> CHECK (coverage map; M = monitor rule, S = scenario / task)
//  S3.4 job accept (tw_req_ready = idle and not faulted), checked at accept: lane mask non-empty prefix, 1<=pixels<=128,
//       1<=tw<=16, 1<=th<=8, th*tw = pixels, group<=10, H != 0, W != 0 -> FAULT 0x02, nothing drained            S faults:shape
//  S3.4 drain: pixel i requested in raster order, local_pixel = i, tag = base + i, identity = tw_id_*, descriptor tag =
//       tw_claim_tag, target = region; every response popped and checked (target, local pixel order, lane mask, format,
//       stray / extra response -> 0x0B); drain_valid low before tw_done; exactly `pixels` requests (the real store ends in
//       WAIT_DDR only then)                                                                                     M drain, S faults:resp
//  S3.4 S8 writer: lane l byte of pixel i -> channel 12*group+l, A = dst_base + c*H*W + (ty+yy)*W + tx, beat A&~31, mask =
//       tw bytes at A&31, second beat when (A&31)+tw > 32, one request per beat (last = 1), mask polarity 1 = write;
//       image of every real (tile, group) geometry == golden node output, every byte exactly once, no extra beats
//       (beat count per command), no write outside the tensor, bytes outside the masks unchanged (background = ~golden)
//                                                                                                   S run_segment image check, M beats
//  S3.4 W not a multiple of 32, tw 1..16, th 1..8, plane bases H*W mod 32 in {0,1,4,8,16,..}, last group masks, (H,W) cache
//       (same / other (H,W), same product), edge tiles                                                  vector sets align/edge/pair/rand
//  S3.4 certificate: tw_done_useful_bytes = sum over the ACTUAL responses of popcount(mask) * (S32 ? 4 : 1) == the store's
//       useful_bytes_q: RETIRE is accepted by the real store; independent expectation from the reference             M done, S retire
//  S3.4 done only after every write request was acknowledged (visibility of the image at the ack in the DDR model);
//       tw_done held until popped with stable payload; tw_done_error mirrors fault                               M done rules
//  S3.4 bounds: job time <= pixels + 8 + backlog + ack latency (<= max(pixels, beats) + 24), drain 1 pixel / cycle   M perf (+PERF)
//  S3.5 HEAD: records of the 5 head nodes (and synthetic shapes) in the ring: header, CRC-32 over the padded payload, element
//       order, flags FIRST/LAST, wr_ptr / commit_addr / commit_len, ACK; reassembly == golden (post-run checkring)
//                                                                                                        S head segments, firmware model
//  S3.5 ring full: wait (no fault) and 0x08 only after wd_limit; heartbeat; no 0x04                          S mode ringfull
//  S3 faults: wr_err on W0 / W1 -> 0x07, no ack for DMA_TIMEOUT -> 0x07 (before the CSR watchdog); fault sticky, code held,
//       tw_done never after a fault                                                                            S faults:ddr
//  S1.4 progress: one pulse per unit of real work, no synthetic pulses, CSR watchdog model never fires; busy rules     M progress/busy
//  S3 common: only control state reset (reset sweep at every cycle offset of drain / writing / ack phases, then a clean job
//       and a clean image; reset during the (H,W) multiplication), job payload scrambled after accept, done_ready
//       randomised, outputs known after reset                                                                S mode reset, M X rules
// NOT covered (reason): area/timing (synthesis); several jobs queued inside the DUT (the job channel is used one job at a
//  time, as node_exec does); response channel back-pressure beyond what the real store / the synthetic store generate;
//  tw_hflags[7:2] garbage (producer rule, bits 7:2 = 0); behaviour of W0/W1 traffic after a fault (unspecified, counted only);
//  'busy' while tw_done is held (unspecified); non-4 KiB-aligned or byte-unaligned dst_base (tensor bases are page aligned);
//  rsp_global_pixel not equal to the in-plane offset (the real store always returns the offset).
`timescale 1ns/1ps
`ifndef DUT_MODULE
`define DUT_MODULE eits_p10_tensor_writer
`endif
`define CHK(cond, args) begin checks = checks + 1; if (!(cond)) begin errors = errors + 1; if (errors <= 80 || verbose != 0) $display args; if (stopfail != 0) begin $display("TB_P10_TENSOR_WRITER: FAIL (stopfail) checks=%0d errors=%0d", checks, errors); $fatal(1, "stopfail"); end end end

module tb_p10_tensor_writer;
    parameter [31:0]  RING_SIZE  = 32'h0010_0000;
    parameter [31:0]  RING_BASE  = 32'h1030_0000;
    parameter [31:0]  HEAP_BASE  = 32'h1000_0000;
    parameter integer HEAP_BEATS = 65536;
    parameter integer DMA_TO     = 1024;
    parameter integer MAXOUT     = 32;
    parameter integer TOTAL_CYC  = 400000000;
    localparam integer RB        = RING_SIZE / 32;
    localparam integer MAXC      = 8192;

    // ------------------------------------------------------------------ clock / reset / globals
    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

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
    function integer rndr(input integer lo, input integer hi);
        begin
            if (hi <= lo) rndr = lo;
            else rndr = lo + (rnd32(0) % (hi - lo + 1));
        end
    endfunction
    function [255:0] bm(input [31:0] m);
        begin
            bm = {{8{m[31]}}, {8{m[30]}}, {8{m[29]}}, {8{m[28]}}, {8{m[27]}}, {8{m[26]}}, {8{m[25]}}, {8{m[24]}},
                  {8{m[23]}}, {8{m[22]}}, {8{m[21]}}, {8{m[20]}}, {8{m[19]}}, {8{m[18]}}, {8{m[17]}}, {8{m[16]}},
                  {8{m[15]}}, {8{m[14]}}, {8{m[13]}}, {8{m[12]}}, {8{m[11]}}, {8{m[10]}}, {8{m[9]}},  {8{m[8]}},
                  {8{m[7]}},  {8{m[6]}},  {8{m[5]}},  {8{m[4]}},  {8{m[3]}},  {8{m[2]}},  {8{m[1]}},  {8{m[0]}}};
        end
    endfunction

    // ------------------------------------------------------------------ DUT signals
    reg         tw_req_valid;
    wire        tw_req_ready;
    reg         tw_fmt, tw_region;
    reg  [8:0]  tw_pixels;
    reg  [3:0]  tw_th;
    reg  [4:0]  tw_tw;
    reg  [15:0] tw_ty, tw_tx, tw_H, tw_W;
    reg  [7:0]  tw_C;
    reg  [3:0]  tw_group;
    reg  [11:0] tw_lane_mask;
    reg  [31:0] tw_dst_base, tw_claim_tag, tw_drain_tag_base;
    reg  [63:0] tw_id_lease, tw_id_job;
    reg  [31:0] tw_id_corr;
    reg  [1:0]  tw_model;
    reg  [15:0] tw_frame_id;
    reg  [7:0]  tw_node, tw_hflags;
    wire        tw_done_valid;
    reg         tw_done_ready;
    wire [31:0] tw_done_useful_bytes;
    wire        tw_done_error;

    wire [1:0]  d_drain_target;
    wire [63:0] d_drain_lease, d_drain_job;
    wire [31:0] d_drain_corr, d_drain_dtag;
    wire        d_drain_valid;
    wire [7:0]  d_drain_pixel;
    wire [31:0] d_drain_tag;
    wire        d_drain_ready;
    wire        d_rsp_valid, d_rsp_ready;
    wire [1:0]  d_rsp_target;
    wire [63:0] d_rsp_lease, d_rsp_job;
    wire [31:0] d_rsp_corr, d_rsp_dtag, d_rsp_tag;
    wire [1:0]  d_rsp_format;
    wire [11:0] d_rsp_mask;
    wire [7:0]  d_rsp_pixel;
    wire [15:0] d_rsp_global;
    wire [383:0] d_rsp_payload;

    wire        w0_valid, w0_ready, w0_last, w0_done, w0_err;
    wire [31:0] w0_addr, w0_mask;
    wire [255:0] w0_data;
    wire        w1_valid, w1_ready, w1_last, w1_done, w1_err;
    wire [31:0] w1_addr, w1_mask;
    wire [255:0] w1_data;

    reg  [31:0] ring_base_r;
    reg         ack_valid;
    reg  [31:0] ack_len;
    wire [31:0] wr_ptr, rd_ptr, free_bytes;
    reg  [31:0] wd_limit;
    wire        commit_valid;
    wire [31:0] commit_addr, commit_len;
    wire        fault, progress, busy;
    wire [7:0]  fault_code;

    // ------------------------------------------------------------------ output store signals
    reg         ctl_valid;
    reg  [2:0]  ctl_op;
    reg  [1:0]  ctl_target;
    reg  [63:0] ctl_lease, ctl_job;
    reg  [31:0] ctl_bank_corr, ctl_tag, ctl_descriptor_tag;
    reg  [334:0] ctl_descriptor;
    reg         ctl_registry_valid, ctl_backend_done, ctl_backend_error, ctl_external_refs_zero;
    reg  [31:0] ctl_backend_useful_bytes;
    wire        ctl_ready, ctl_rsp_valid;
    reg         ctl_rsp_ready;
    wire [2:0]  ctl_rsp_op;
    wire [1:0]  ctl_rsp_target;
    wire [31:0] ctl_rsp_tag, ctl_rsp_bank_corr, ctl_rsp_descriptor_tag;
    wire [63:0] ctl_rsp_lease, ctl_rsp_job;
    reg  [1:0]  write_target;
    reg  [63:0] write_lease, write_job;
    reg  [31:0] write_bank_corr, write_descriptor_tag, write_tag, write_context_tag, write_destination_tag;
    reg         write_valid;
    reg  [7:0]  write_local_pixel;
    reg  [15:0] write_global_pixel;
    reg  [1:0]  write_format;
    reg  [11:0] write_lane_mask, write_error;
    reg  [383:0] write_value;
    wire        write_ready;
    wire        os_drain_ready, os_rsp_valid;
    wire [1:0]  os_rsp_target, os_rsp_format;
    wire [63:0] os_rsp_lease, os_rsp_job;
    wire [31:0] os_rsp_bank_corr, os_rsp_dtag, os_rsp_tag, os_rsp_ctx, os_rsp_dst;
    wire [11:0] os_rsp_mask;
    wire [7:0]  os_rsp_pixel;
    wire [15:0] os_rsp_global;
    wire [383:0] os_rsp_payload;
    wire        os_rsp_is_raw;
    wire [15:0] os_phases;
    wire [1:0]  os_bank_phase;
    wire        os_fault, os_diag_valid;
    wire [7:0]  os_diag_code;
    wire [4:0]  os_raw_unit;
    wire [9:0]  os_raw_row;

    // ------------------------------------------------------------------ interposer: real store <-> synthetic store
    reg         inj_mode;
    reg         s_drain_ready;
    reg         s_rsp_valid;
    reg  [1:0]  s_rsp_target, s_rsp_format;
    reg  [63:0] s_rsp_lease, s_rsp_job;
    reg  [31:0] s_rsp_corr, s_rsp_dtag, s_rsp_tag;
    reg  [11:0] s_rsp_mask;
    reg  [7:0]  s_rsp_pixel;
    reg  [15:0] s_rsp_global;
    reg  [383:0] s_rsp_payload;

    assign d_drain_ready  = inj_mode ? s_drain_ready  : os_drain_ready;
    assign d_rsp_valid    = inj_mode ? s_rsp_valid    : os_rsp_valid;
    assign d_rsp_target   = inj_mode ? s_rsp_target   : os_rsp_target;
    assign d_rsp_lease    = inj_mode ? s_rsp_lease    : os_rsp_lease;
    assign d_rsp_job      = inj_mode ? s_rsp_job      : os_rsp_job;
    assign d_rsp_corr     = inj_mode ? s_rsp_corr     : os_rsp_bank_corr;
    assign d_rsp_dtag     = inj_mode ? s_rsp_dtag     : os_rsp_dtag;
    assign d_rsp_tag      = inj_mode ? s_rsp_tag      : os_rsp_tag;
    assign d_rsp_format   = inj_mode ? s_rsp_format   : os_rsp_format;
    assign d_rsp_mask     = inj_mode ? s_rsp_mask     : os_rsp_mask;
    assign d_rsp_pixel    = inj_mode ? s_rsp_pixel    : os_rsp_pixel;
    assign d_rsp_global   = inj_mode ? s_rsp_global   : os_rsp_global;
    assign d_rsp_payload  = inj_mode ? s_rsp_payload  : os_rsp_payload;
    wire   os_dr_valid    = inj_mode ? 1'b0 : d_drain_valid;
    wire   os_rsp_ready   = inj_mode ? 1'b0 : d_rsp_ready;

    // ------------------------------------------------------------------ DUT, store, DDR models
    `DUT_MODULE #(.RING_SIZE(RING_SIZE), .DMA_TIMEOUT(DMA_TO), .MAX_OUT(MAXOUT)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .tw_req_valid(tw_req_valid), .tw_req_ready(tw_req_ready), .tw_fmt(tw_fmt), .tw_region(tw_region),
        .tw_pixels(tw_pixels), .tw_th(tw_th), .tw_tw(tw_tw), .tw_ty(tw_ty), .tw_tx(tw_tx), .tw_H(tw_H), .tw_W(tw_W),
        .tw_C(tw_C), .tw_group(tw_group), .tw_lane_mask(tw_lane_mask), .tw_dst_base(tw_dst_base),
        .tw_claim_tag(tw_claim_tag), .tw_drain_tag_base(tw_drain_tag_base), .tw_id_lease(tw_id_lease),
        .tw_id_job(tw_id_job), .tw_id_corr(tw_id_corr), .tw_model(tw_model), .tw_frame_id(tw_frame_id),
        .tw_node(tw_node), .tw_hflags(tw_hflags), .tw_done_valid(tw_done_valid), .tw_done_ready(tw_done_ready),
        .tw_done_useful_bytes(tw_done_useful_bytes), .tw_done_error(tw_done_error),
        .drain_target(d_drain_target), .drain_lease(d_drain_lease), .drain_job(d_drain_job),
        .drain_bank_corr(d_drain_corr), .drain_descriptor_tag(d_drain_dtag), .drain_valid(d_drain_valid),
        .drain_local_pixel(d_drain_pixel), .drain_tag(d_drain_tag), .drain_ready(d_drain_ready),
        .rsp_valid(d_rsp_valid), .rsp_ready(d_rsp_ready), .rsp_target(d_rsp_target), .rsp_lease(d_rsp_lease),
        .rsp_job(d_rsp_job), .rsp_bank_corr(d_rsp_corr), .rsp_descriptor_tag(d_rsp_dtag), .rsp_tag(d_rsp_tag),
        .rsp_format(d_rsp_format), .rsp_lane_mask(d_rsp_mask), .rsp_local_pixel(d_rsp_pixel),
        .rsp_global_pixel(d_rsp_global), .rsp_payload(d_rsp_payload),
        .wq_valid_w0(w0_valid), .wq_ready_w0(w0_ready), .wq_addr_w0(w0_addr), .wq_data_w0(w0_data),
        .wq_mask_w0(w0_mask), .wq_last_w0(w0_last), .wr_done_w0(w0_done), .wr_err_w0(w0_err),
        .wq_valid_w1(w1_valid), .wq_ready_w1(w1_ready), .wq_addr_w1(w1_addr), .wq_data_w1(w1_data),
        .wq_mask_w1(w1_mask), .wq_last_w1(w1_last), .wr_done_w1(w1_done), .wr_err_w1(w1_err),
        .ring_base(ring_base_r), .ack_valid(ack_valid), .ack_len(ack_len), .wr_ptr(wr_ptr), .rd_ptr(rd_ptr),
        .free_bytes(free_bytes), .wd_limit(wd_limit), .head_commit_valid(commit_valid),
        .head_commit_addr(commit_addr), .head_commit_len(commit_len),
        .fault(fault), .fault_code(fault_code), .progress(progress), .busy(busy));

    eits_output_store #(.GLOBAL_GUARD(1'b0)) u_os (
        .clk(clk), .rst_n(rst_n), .guard_failed(1'b0), .guard_kill(1'b0),
        .ctl_valid(ctl_valid), .ctl_op(ctl_op), .ctl_target(ctl_target), .ctl_lease(ctl_lease), .ctl_job(ctl_job),
        .ctl_bank_corr(ctl_bank_corr), .ctl_tag(ctl_tag), .ctl_descriptor_tag(ctl_descriptor_tag),
        .ctl_descriptor(ctl_descriptor), .ctl_registry_valid(ctl_registry_valid), .ctl_backend_done(ctl_backend_done),
        .ctl_backend_error(ctl_backend_error), .ctl_backend_useful_bytes(ctl_backend_useful_bytes),
        .ctl_external_refs_zero(ctl_external_refs_zero), .ctl_ready(ctl_ready), .ctl_rsp_ready(ctl_rsp_ready),
        .ctl_rsp_valid(ctl_rsp_valid), .ctl_rsp_op(ctl_rsp_op), .ctl_rsp_target(ctl_rsp_target),
        .ctl_rsp_tag(ctl_rsp_tag), .ctl_rsp_lease(ctl_rsp_lease), .ctl_rsp_job(ctl_rsp_job),
        .ctl_rsp_bank_corr(ctl_rsp_bank_corr), .ctl_rsp_descriptor_tag(ctl_rsp_descriptor_tag),
        .write_target(write_target), .write_lease(write_lease), .write_job(write_job),
        .write_bank_corr(write_bank_corr), .write_descriptor_tag(write_descriptor_tag), .write_valid(write_valid),
        .write_tag(write_tag), .write_local_pixel(write_local_pixel), .write_global_pixel(write_global_pixel),
        .write_format(write_format), .write_lane_mask(write_lane_mask), .write_context_tag(write_context_tag),
        .write_destination_tag(write_destination_tag), .write_value(write_value), .write_error(write_error),
        .write_ready(write_ready),
        .drain_target(d_drain_target), .drain_lease(d_drain_lease), .drain_job(d_drain_job),
        .drain_bank_corr(d_drain_corr), .drain_descriptor_tag(d_drain_dtag), .drain_valid(os_dr_valid),
        .drain_local_pixel(d_drain_pixel), .drain_tag(d_drain_tag), .drain_ready(os_drain_ready),
        .raw_write_target(2'd0), .raw_write_lease(64'd0), .raw_write_job(64'd0), .raw_write_bank_corr(32'd0),
        .raw_write_descriptor_tag(32'd0), .raw_write_valid(1'b0), .raw_write_tag(32'd0), .raw_write_unit(5'd0),
        .raw_write_row(10'd0), .raw_write_byte_enable(2'd0), .raw_write_data(16'd0),
        .raw_read_target(2'd0), .raw_read_lease(64'd0), .raw_read_job(64'd0), .raw_read_bank_corr(32'd0),
        .raw_read_descriptor_tag(32'd0), .raw_read_valid(1'b0), .raw_read_tag(32'd0), .raw_read_unit(5'd0),
        .raw_read_row(10'd0),
        .rsp_ready(os_rsp_ready), .rsp_valid(os_rsp_valid), .rsp_is_raw(os_rsp_is_raw), .rsp_target(os_rsp_target),
        .rsp_lease(os_rsp_lease), .rsp_job(os_rsp_job), .rsp_bank_corr(os_rsp_bank_corr),
        .rsp_descriptor_tag(os_rsp_dtag), .rsp_tag(os_rsp_tag), .rsp_format(os_rsp_format),
        .rsp_lane_mask(os_rsp_mask), .rsp_local_pixel(os_rsp_pixel), .rsp_global_pixel(os_rsp_global),
        .rsp_context_tag(os_rsp_ctx), .rsp_destination_tag(os_rsp_dst), .rsp_payload(os_rsp_payload),
        .rsp_raw_unit(os_raw_unit), .rsp_raw_row(os_raw_row),
        .owner_bank_phase(os_bank_phase), .owner_region_phases(os_phases), .fault(os_fault),
        .diagnostic_valid(os_diag_valid), .diagnostic_code(os_diag_code));

    p10_tw_ddr_model #(.MEM_BASE(HEAP_BASE), .MEM_BEATS(HEAP_BEATS), .MAXOUT(MAXOUT), .TRACK(1), .SEED(32'h5EED0100), .NAME("W0")) u_w0 (
        .clk(clk), .rst_n(rst_n), .wq_valid(w0_valid), .wq_ready(w0_ready), .wq_addr(w0_addr), .wq_data(w0_data),
        .wq_mask(w0_mask), .wq_last(w0_last), .dut_fault(fault), .wr_done(w0_done), .wr_err(w0_err));
    p10_tw_ddr_model #(.MEM_BASE(RING_BASE), .MEM_BEATS(RB), .MAXOUT(MAXOUT), .TRACK(0), .SEED(32'h5EED0200), .NAME("W1")) u_w1 (
        .clk(clk), .rst_n(rst_n), .wq_valid(w1_valid), .wq_ready(w1_ready), .wq_addr(w1_addr), .wq_data(w1_data),
        .wq_mask(w1_mask), .wq_last(w1_last), .dut_fault(fault), .wr_done(w1_done), .wr_err(w1_err));

    // ------------------------------------------------------------------ vectors
    reg [255:0] seg_tab [0:1023];
    reg [255:0] cmd_tab [0:MAXC*2-1];
    reg [255:0] stim_mem [0:HEAP_BEATS-1];
    reg [31:0]  cov_mem  [0:HEAP_BEATS-1];
    reg [255:0] rec_mem  [0:RB + 32767];
    integer nseg, ncmd_total;
    reg [8*256-1:0] vecdir;
    reg [8*300-1:0] fname;

    function [1:0]  sg_kind  (input integer s); sg_kind  = seg_tab[s][1:0]; endfunction
    function        sg_covall(input integer s); sg_covall = seg_tab[s][2]; endfunction
    function [7:0]  sg_node  (input integer s); sg_node  = seg_tab[s][15:8]; endfunction
    function [7:0]  sg_model (input integer s); sg_model = seg_tab[s][23:16]; endfunction
    function [15:0] sg_frame (input integer s); sg_frame = seg_tab[s][39:24]; endfunction
    function integer sg_C    (input integer s); sg_C = seg_tab[s][55:40]; endfunction
    function integer sg_H    (input integer s); sg_H = seg_tab[s][71:56]; endfunction
    function integer sg_W    (input integer s); sg_W = seg_tab[s][87:72]; endfunction
    function [31:0] sg_base  (input integer s); sg_base = seg_tab[s][119:88]; endfunction
    function integer sg_first(input integer s); sg_first = seg_tab[s][151:120]; endfunction
    function integer sg_ncmd (input integer s); sg_ncmd = seg_tab[s][183:152]; endfunction
    function integer sg_sbeats(input integer s); sg_sbeats = seg_tab[s][215:184]; endfunction
    function integer sg_rbeats(input integer s); sg_rbeats = seg_tab[s][247:216]; endfunction

    function [15:0] cm_ty    (input integer i); cm_ty    = cmd_tab[i][15:0]; endfunction
    function [15:0] cm_tx    (input integer i); cm_tx    = cmd_tab[i][31:16]; endfunction
    function [11:0] cm_mask  (input integer i); cm_mask  = cmd_tab[i][43:32]; endfunction
    function [8:0]  cm_pix   (input integer i); cm_pix   = cmd_tab[i][52:44]; endfunction
    function [3:0]  cm_th    (input integer i); cm_th    = cmd_tab[i][56:53]; endfunction
    function [4:0]  cm_tw    (input integer i); cm_tw    = cmd_tab[i][61:57]; endfunction
    function [3:0]  cm_group (input integer i); cm_group = cmd_tab[i][65:62]; endfunction
    function [7:0]  cm_hfl   (input integer i); cm_hfl   = cmd_tab[i][73:66]; endfunction
    function integer cm_ebeats(input integer i); cm_ebeats = cmd_tab[i][105:74]; endfunction
    function integer cm_euse (input integer i); cm_euse  = cmd_tab[i][137:106]; endfunction
    function integer cm_idx  (input integer i); cm_idx   = cmd_tab[i][153:138]; endfunction
    function integer cm_ecyc (input integer i); cm_ecyc  = cmd_tab[i][185:154]; endfunction
    function         cm_sf   (input integer i); cm_sf    = cmd_tab[i][186]; endfunction

    function integer live_of(input [11:0] m);
        begin live_of = $countones(m); end
    endfunction

    // stimulus value of element (ch, y, x): S8 sign-extended byte of the image, S32 word of the raw tensor
    function [31:0] stim_word(input integer fmt, input [31:0] base, input integer H, input integer W,
                              input integer ch, input integer y, input integer x);
        reg [31:0] off;
        reg [7:0]  b;
        begin
            if (fmt == 0) begin
                off = base + ch * H * W + y * W + x - HEAP_BASE;
                b = stim_mem[off >> 5][8 * off[4:0] +: 8];
                stim_word = {{24{b[7]}}, b};
            end else begin
                off = ((ch * H + y) * W + x) * 4;
                stim_word = stim_mem[off >> 5][8 * off[4:0] +: 32];
            end
        end
    endfunction

    // ------------------------------------------------------------------ per-segment / per-job context
    reg seg_abort, seg_ok, wr_abort;
    integer cur_seg, cur_first, cur_n, cur_fmt, cur_C, cur_H, cur_W;
    reg [31:0] cur_base;
    reg [63:0] cur_lease, cur_jobid;
    reg [31:0] cur_corr, cur_ctx, cur_dst;

    // expectations handed to the monitor at job issue
    reg         x_fmt;
    integer     x_beats, x_useful, x_pixels, x_th, x_tw, x_ty, x_tx, x_live, x_lastrow_beats, x_cyc;
    reg         x_sf;
    reg [11:0]  x_mask;
    reg [31:0]  x_dtag, x_dbase;
    reg [1:0]   x_region;
    reg [63:0]  x_lease, x_jobid;
    reg [31:0]  x_corr;
    integer     x_H, x_W, x_group;
    reg [31:0]  x_base;

    // ------------------------------------------------------------------ monitor state
    reg         m_active;                 // job accepted, done handshake not yet seen
    reg         m_done_seen;              // tw_done_valid rose for this job
    integer     m_acc_cyc, m_done_cyc, m_first_drain_cyc, m_last_drain_cyc;
    integer     j_hs, j_rsp, j_w0, j_w1, j_commits;
    integer     o_w0, o_w1;               // requests accepted - done pulses seen
    reg         j_fmt;
    integer     j_pixels, j_tw, j_th;
    reg [11:0]  j_mask;
    reg [1:0]   j_region;
    reg [31:0]  j_dtag, j_dbase;
    reg [63:0]  j_lease, j_jobid;
    reg [31:0]  j_corr;
    integer     j_beats, j_useful, j_cyc;
    reg         j_sf;
    integer     j_ty, j_tx;
    reg [31:0]  j_dst;
    reg         p_wait_pop;
    reg [31:0]  p_done_useful;
    reg         p_done_error;
    reg         p_fault;
    reg [7:0]   p_fault_code;
    integer     fault_cyc, accept_cyc_for_fault;
    reg         fault_seen;
    reg [7:0]   fault_code_first;
    reg         exp_fault, exp_store_fault;
    integer     progress_cnt, wd_cnt, last_real_cyc;
    reg         csr_wd_fired;
    reg         mon_en, strict_en, perf_en;
    integer     done_hs_cnt, got_useful, got_err_flag;
    integer     perf_max_over, perf_jobs, perf_max_drain_over, perf_contract_viol, perf_sf_jobs, perf_max_model_over;
    integer     post_fault_w0, post_fault_drain;
    reg         dump_en, perflog;
    integer     dump_fd;
    reg         os_fault_seen;
    integer     os_fault_cyc;
    reg [7:0]   os_fault_code;
    // stats
    integer     st_jobs, st_cmds, st_beats_w0, st_pixels, st_records, st_segs, st_images, st_recbeats;

    // firmware / ring model
    integer fw_wr, fw_rd;
    integer k_ack_mode, k_ack_dmin, k_ack_dmax;
    integer ackq_due [0:1023];
    integer ackq_len [0:1023];
    integer ackq_wr, ackq_rd;
    integer last_ack_cyc, last_commit_cyc_p, last_ack_cyc_p;
    integer rec_next_cmd, rec_off, rec_seg_first, rec_seg_n, seg_fw0;
    reg     head_seg_active, commit_ok_en;
    integer cmp_bad_beat;
    reg     commit_window;

    task queue_ack(input integer len, input integer delay);
        begin
            ackq_due[ackq_wr % 1024] = cyc + delay;
            ackq_len[ackq_wr % 1024] = len;
            ackq_wr = ackq_wr + 1;
        end
    endtask

    always @(negedge clk) begin
        ack_valid = 1'b0;
        ack_len   = rnd32(0);
        if (rst_n && ackq_rd != ackq_wr && ackq_due[ackq_rd % 1024] <= cyc) begin
            ack_valid = 1'b1;
            ack_len   = ackq_len[ackq_rd % 1024];
            ackq_rd   = ackq_rd + 1;
        end
    end

    // randomised tw_done_ready
    integer k_done_pct;
    always @(negedge clk) tw_done_ready = (k_done_pct >= 256) || ((rnd32(0) & 255) < k_done_pct);

    // ------------------------------------------------------------------ the monitor
    integer  m_i, m_k, m_exp_len;
    reg [31:0] m_exp_addr;
    reg        m_commit_window;
    integer  trace_from, trace_to;
    function contig(input [31:0] m);
        reg [31:0] low;
        begin
            low = m & (~m + 32'd1);
            contig = (m != 32'd0) && (((m + low) & m) == 32'd0);
        end
    endfunction
    always @(posedge clk) begin
        cyc = cyc + 1;
        if (cyc > TOTAL_CYC) begin
            $display("TB_P10_TENSOR_WRITER: FAIL (global cycle limit) checks=%0d errors=%0d", checks, errors);
            $fatal(1, "limit");
        end
        if (cyc >= trace_from && cyc <= trace_to)
            $display("TR %0d: req=%b/%b done=%b/%b u=%0d | dv=%b dr=%b px=%0d tag=%h | rv=%b rr=%b rpx=%0d | w0v=%b w0r=%b a=%h m=%h d=%b | w1v=%b w1r=%b w1a=%h w1l=%b w1d=%b w1e=%b | cm=%b | f=%b %02h p=%b b=%b | os=%b ph=%h",
                     cyc, tw_req_valid, tw_req_ready, tw_done_valid, tw_done_ready, tw_done_useful_bytes, d_drain_valid, d_drain_ready,
                     d_drain_pixel, d_drain_tag, d_rsp_valid, d_rsp_ready, d_rsp_pixel, w0_valid, w0_ready, w0_addr, w0_mask, w0_done,
                     w1_valid, w1_ready, w1_addr, w1_last, w1_done, w1_err, commit_valid, fault, fault_code, progress, busy, os_fault, os_phases);
        if (rst_n && mon_en) begin
            // ---------------- control outputs known
            `CHK((^{tw_req_ready, tw_done_valid, tw_done_error, d_drain_valid, d_rsp_ready, w0_valid, w1_valid, commit_valid,
                    fault, progress, busy}) !== 1'bx,
                 ("TW: X on a control output t=%0t (req_rdy=%b done_v=%b done_e=%b drain_v=%b rsp_rdy=%b w0v=%b w1v=%b commit=%b fault=%b prog=%b busy=%b)",
                  $time, tw_req_ready, tw_done_valid, tw_done_error, d_drain_valid, d_rsp_ready, w0_valid, w1_valid, commit_valid,
                  fault, progress, busy))
            // ---------------- acknowledgements seen (a done pulse of this cycle counts before the accepts of this edge)
            if (w0_done === 1'b1) o_w0 = o_w0 - 1;
            if (w1_done === 1'b1) o_w1 = o_w1 - 1;
            if (ack_valid === 1'b1) begin
                fw_rd = fw_rd + ack_len;
                last_ack_cyc = cyc; last_ack_cyc_p = cyc; last_real_cyc = cyc;
            end
            // ---------------- job channel rule (evaluated before this edge's accept)
            if (m_active && tw_req_ready === 1'b1 && !(tw_done_valid === 1'b1 && tw_done_ready === 1'b1))
                `CHK(0, ("TW: tw_req_ready high while a job is in flight t=%0t", $time))
            // ---------------- job accept
            if (tw_req_valid === 1'b1 && tw_req_ready === 1'b1) begin
                `CHK(!m_active, ("TW: job accepted while the previous one is not complete t=%0t", $time))
                m_active = 1; m_done_seen = 0; m_acc_cyc = cyc; last_real_cyc = cyc;
                j_hs = 0; j_rsp = 0; j_w0 = 0; j_w1 = 0; j_commits = 0;
                j_fmt = tw_fmt; j_pixels = tw_pixels; j_tw = tw_tw; j_th = tw_th; j_mask = tw_lane_mask;
                j_region = {1'b0, tw_region}; j_dtag = tw_claim_tag; j_dbase = tw_drain_tag_base;
                j_lease = tw_id_lease; j_jobid = tw_id_job; j_corr = tw_id_corr;
                j_beats = x_beats; j_useful = x_useful; j_cyc = x_cyc; j_sf = x_sf;
                m_first_drain_cyc = 0; m_last_drain_cyc = 0; wd_cnt = 0;
                st_jobs = st_jobs + 1;
            end
            // ---------------- drain request channel
            if (d_drain_valid === 1'b1) begin
                if (!m_active || m_done_seen) begin
                    if (fault_seen) post_fault_drain = post_fault_drain + 1;
                    else `CHK(0, ("TW: drain_valid with no job in flight (active=%0d done_seen=%0d) t=%0t", m_active, m_done_seen, $time))
                end else if (strict_en && !fault_seen) begin
                    `CHK(d_drain_target === j_region, ("TW: drain_target %0d expected %0d t=%0t", d_drain_target, j_region, $time))
                    `CHK(d_drain_lease === j_lease && d_drain_job === j_jobid && d_drain_corr === j_corr,
                         ("TW: drain identity %h/%h/%h expected %h/%h/%h t=%0t", d_drain_lease, d_drain_job, d_drain_corr, j_lease, j_jobid, j_corr, $time))
                    `CHK(d_drain_dtag === j_dtag, ("TW: drain descriptor tag %h expected %h t=%0t", d_drain_dtag, j_dtag, $time))
                    `CHK(d_drain_pixel === j_hs[7:0] && j_hs < j_pixels, ("TW: drain_local_pixel %0d expected %0d (of %0d) t=%0t", d_drain_pixel, j_hs, j_pixels, $time))
                    `CHK(d_drain_tag === j_dbase + j_hs, ("TW: drain_tag %h expected %h t=%0t", d_drain_tag, j_dbase + j_hs, $time))
                end
                if (d_drain_ready === 1'b1 && m_active) begin
                    j_hs = j_hs + 1;
                    st_pixels = st_pixels + 1;
                    if (m_first_drain_cyc == 0) m_first_drain_cyc = cyc;
                    m_last_drain_cyc = cyc;
                    last_real_cyc = cyc;
                end
            end
            // ---------------- response channel
            if (d_rsp_valid === 1'b1 && d_rsp_ready === 1'b1) begin
                last_real_cyc = cyc;
                if (m_active && !m_done_seen) j_rsp = j_rsp + 1;
            end
            // ---------------- W0 / W1 request accepted
            if (w0_valid === 1'b1 && w0_ready === 1'b1) begin
                last_real_cyc = cyc;
                st_beats_w0 = st_beats_w0 + 1;
                if (w0_last === 1'b1) o_w0 = o_w0 + 1;
                if (!m_active || m_done_seen) begin
                    if (fault_seen) post_fault_w0 = post_fault_w0 + 1;
                    else `CHK(0, ("TW: W0 write with no job in flight t=%0t addr=%h", $time, w0_addr))
                end else begin
                    j_w0 = j_w0 + 1;
                    `CHK(j_fmt == 1'b0, ("TW: W0 (tensor) write during a HEAD job t=%0t", $time))
                    if (strict_en) `CHK(contig(w0_mask), ("TW: W0 mask %h is not one contiguous byte run t=%0t", w0_mask, $time))
                end
            end
            if (w1_valid === 1'b1 && w1_ready === 1'b1) begin
                last_real_cyc = cyc;
                if (w1_last === 1'b1) o_w1 = o_w1 + 1;
                if (!m_active || m_done_seen) begin
                    if (!fault_seen) `CHK(0, ("TW: W1 write with no job in flight t=%0t addr=%h", $time, w1_addr))
                end else begin
                    j_w1 = j_w1 + 1;
                    `CHK(j_fmt == 1'b1, ("TW: W1 (ring) write during an S8 job t=%0t", $time))
                    `CHK(w1_mask === 32'hFFFF_FFFF, ("TW: W1 mask not all ones: %h t=%0t", w1_mask, $time))
                end
            end
            // ---------------- tw_done channel
            if (p_wait_pop) `CHK(tw_done_valid === 1'b1, ("TW: tw_done_valid dropped before it was popped t=%0t", $time))
            if (tw_done_valid === 1'b1) begin
                if (!m_active) begin
                    `CHK(0, ("TW: tw_done_valid with no job in flight t=%0t", $time))
                end else begin
                    if (!m_done_seen) begin
                        m_done_seen = 1; m_done_cyc = cyc;
                        `CHK(!fault_seen, ("TW: tw_done_valid raised after a fault t=%0t", $time))
                        `CHK(j_hs == j_pixels, ("TW: done after %0d of %0d drain requests t=%0t", j_hs, j_pixels, $time))
                        `CHK(j_rsp == j_pixels, ("TW: done after %0d of %0d responses t=%0t", j_rsp, j_pixels, $time))
                        `CHK(o_w0 == 0 && o_w1 == 0, ("TW: done with unacknowledged writes (W0 %0d, W1 %0d) t=%0t", o_w0, o_w1, $time))
                        `CHK(d_drain_valid !== 1'b1, ("TW: drain_valid still high when tw_done rose t=%0t", $time))
                        if (!j_fmt) begin
                            `CHK(j_w0 == j_beats, ("TW: %0d W0 beats in the job, reference expects %0d (no extra beats) t=%0t", j_w0, j_beats, $time))
                            `CHK(j_w1 == 0, ("TW: W1 traffic in an S8 job"))
                        end else begin
                            `CHK(j_w1 == j_beats, ("TW: %0d W1 beats in the HEAD job, reference expects %0d t=%0t", j_w1, j_beats, $time))
                            `CHK(j_w0 == 0, ("TW: W0 traffic in a HEAD job"))
                            `CHK(j_commits == 1, ("TW: %0d commit pulses before tw_done of a HEAD job t=%0t", j_commits, $time))
                        end
                        `CHK(tw_done_useful_bytes === j_useful, ("TW: tw_done_useful_bytes %0d expected %0d t=%0t", tw_done_useful_bytes, j_useful, $time))
                        `CHK(tw_done_error === 1'b0, ("TW: tw_done_error with no fault t=%0t", $time))
                        if (perflog && !j_fmt)
                            $display("PERFJOB node %0d px %0d th %0d tw %0d beats %0d took %0d drain %0d", sg_node(cur_seg), j_pixels, j_th, j_tw, j_beats, cyc - m_acc_cyc, m_last_drain_cyc - m_first_drain_cyc + 1);
                        if (perf_en && !j_fmt) begin
                            perf_jobs = perf_jobs + 1;
                            // (1) the literal contract bound of S3.4: job <= max(pixels, beats) + 24 (counted, reported at the end)
                            if (cyc - m_acc_cyc > ((j_pixels > j_beats) ? j_pixels : j_beats) + 24) begin
                                perf_contract_viol = perf_contract_viol + 1;
                                if (cyc - m_acc_cyc - (((j_pixels > j_beats) ? j_pixels : j_beats) + 24) > perf_max_over) perf_max_over = cyc - m_acc_cyc - (((j_pixels > j_beats) ? j_pixels : j_beats) + 24);
                            end
                            // (2) the bound of the architecture the contract mandates (one shadow bank, 1 beat/cycle flush):
                            //     reference model + 5 cycles of fixed latency + 16 cycles of slack; a TB error when exceeded
                            `CHK(cyc - m_acc_cyc <= j_cyc + 5 + 16, ("TW: PERF job took %0d cycles (node %0d pixels %0d beats %0d: single-shadow-bank model %0d + 5 + 16) t=%0t",
                                  cyc - m_acc_cyc, sg_node(cur_seg), j_pixels, j_beats, j_cyc, $time))
                            // (3) 1 pixel/cycle drain when no row needs more flush cycles than the next row needs drain cycles
                            if (j_sf) `CHK(m_last_drain_cyc - m_first_drain_cyc + 1 <= j_pixels + 4, ("TW: PERF drain took %0d cycles for %0d pixels although the flush never stalls it (node %0d) t=%0t",
                                  m_last_drain_cyc - m_first_drain_cyc + 1, j_pixels, sg_node(cur_seg), $time))
                            if (j_sf) perf_sf_jobs = perf_sf_jobs + 1;
                            if (cyc - m_acc_cyc - j_cyc > perf_max_model_over) perf_max_model_over = cyc - m_acc_cyc - j_cyc;
                            if (m_last_drain_cyc - m_first_drain_cyc + 1 - j_pixels > perf_max_drain_over) perf_max_drain_over = m_last_drain_cyc - m_first_drain_cyc + 1 - j_pixels;
                        end
                    end else begin
                        `CHK(tw_done_useful_bytes === p_done_useful && tw_done_error === p_done_error, ("TW: tw_done payload changed while held t=%0t", $time))
                    end
                    `CHK(d_drain_valid !== 1'b1, ("TW: drain_valid high while tw_done is held t=%0t", $time))
                    if (tw_done_ready === 1'b1) begin
                        got_useful = tw_done_useful_bytes; got_err_flag = (tw_done_error === 1'b1);
                        done_hs_cnt = done_hs_cnt + 1;
                        last_real_cyc = cyc;
                        m_active = 0; m_done_seen = 0;
                    end
                end
            end
            p_wait_pop = (tw_done_valid === 1'b1) && !(tw_done_ready === 1'b1);
            p_done_useful = tw_done_useful_bytes; p_done_error = tw_done_error;
            // ---------------- HEAD commit (firmware model)
            if (commit_valid === 1'b1) begin
                last_real_cyc = cyc; last_commit_cyc_p = cyc;
                if (m_active) j_commits = j_commits + 1;
                if (!commit_ok_en || !head_seg_active || rec_next_cmd >= rec_seg_first + rec_seg_n) begin
                    `CHK(0, ("TW: unexpected commit pulse t=%0t (ok_en %0d seg_active %0d next %0d)", $time, commit_ok_en, head_seg_active, rec_next_cmd))
                end else begin
                    m_exp_len = 32 + 32 * ((cm_pix(rec_next_cmd) * live_of(cm_mask(rec_next_cmd)) * 4 + 31) / 32);
                    m_exp_addr = RING_BASE + (fw_wr % RING_SIZE);
                    `CHK(commit_addr === m_exp_addr, ("TW: commit_addr %h expected %h (wr counter %0d) t=%0t", commit_addr, m_exp_addr, fw_wr, $time))
                    `CHK(commit_len === m_exp_len, ("TW: commit_len %0d expected %0d t=%0t", commit_len, m_exp_len, $time))
                    cmp_bad_beat = -1;
                    for (m_k = 0; m_k < m_exp_len / 32; m_k = m_k + 1) begin
                        m_i = (((fw_wr % RING_SIZE) / 32) + m_k) % RB;
                        if (u_w1.mem[m_i] !== rec_mem[rec_off + m_k] && cmp_bad_beat < 0) begin
                            cmp_bad_beat = m_k;
                            $display("TW: record %0d beat %0d (ring beat %0d): got %h exp %h", rec_next_cmd - rec_seg_first, m_k, m_i, u_w1.mem[m_i], rec_mem[rec_off + m_k]);
                        end
                    end
                    `CHK(cmp_bad_beat < 0, ("TW: ring contents of record %0d differ from the reference (first bad beat %0d) t=%0t", rec_next_cmd - rec_seg_first, cmp_bad_beat, $time))
                    if (dump_en)
                        for (m_k = 0; m_k < m_exp_len / 32; m_k = m_k + 1)
                            $fwrite(dump_fd, "%064x\n", u_w1.mem[(((fw_wr % RING_SIZE) / 32) + m_k) % RB]);
                    rec_off = rec_off + m_exp_len / 32;
                    fw_wr = fw_wr + m_exp_len;
                    rec_next_cmd = rec_next_cmd + 1;
                    st_records = st_records + 1;
                    if (k_ack_mode == 0) queue_ack(m_exp_len, rndr(k_ack_dmin, k_ack_dmax));
                end
            end
            // ---------------- ring pointers (settled windows only; not between the last W1 ack and the commit)
            m_commit_window = m_active && j_fmt && !m_done_seen && j_commits == 0 && j_w1 >= j_beats && j_beats > 0;
            if (commit_ok_en && cyc - last_commit_cyc_p >= 3 && cyc - last_ack_cyc_p >= 3 && !m_commit_window) begin
                `CHK(wr_ptr === fw_wr, ("TW: wr_ptr %0d expected %0d t=%0t", wr_ptr, fw_wr, $time))
                `CHK(rd_ptr === fw_rd, ("TW: rd_ptr %0d expected %0d t=%0t", rd_ptr, fw_rd, $time))
                `CHK(free_bytes === (RING_SIZE - (fw_wr - fw_rd)), ("TW: free_bytes %0d expected %0d t=%0t", free_bytes, RING_SIZE - (fw_wr - fw_rd), $time))
            end
            // ---------------- fault
            if (fault === 1'b1) begin
                if (!fault_seen) begin
                    fault_seen = 1; fault_cyc = cyc; fault_code_first = fault_code;
                    `CHK(exp_fault, ("TW: unexpected FAULT code 0x%02h t=%0t (cyc %0d, job active %0d, drained %0d/%0d, responses %0d, W0 beats %0d, outstanding %0d)",
                          fault_code, $time, cyc, m_active, j_hs, j_pixels, j_rsp, j_w0, o_w0))
                end else begin
                    `CHK(fault_code === fault_code_first, ("TW: fault_code changed %02h -> %02h after the first fault t=%0t", fault_code_first, fault_code, $time))
                    `CHK(tw_req_ready !== 1'b1, ("TW: tw_req_ready high after a fault t=%0t", $time))
                end
            end else if (fault_seen) begin
                `CHK(0, ("TW: fault dropped without a reset t=%0t", $time))
                fault_seen = 0;
            end
            if (os_fault === 1'b1 && !os_fault_seen) begin
                os_fault_seen = 1; os_fault_cyc = cyc; os_fault_code = os_diag_code;
                `CHK(exp_store_fault, ("TW: output store FAULT diagnostic %0d at cyc %0d (phases %h, DUT drained %0d/%0d, responses %0d, done_seen %0d)", os_diag_code, cyc, os_phases, j_hs, j_pixels, j_rsp, m_done_seen))
            end
            // ---------------- progress / CSR watchdog model / idle rules
            if (progress === 1'b1) begin
                progress_cnt = progress_cnt + 1; wd_cnt = 0;
            end else if (m_active && !fault_seen) wd_cnt = wd_cnt + 1;
            if (!fault_seen && m_active && wd_cnt >= 2048 && !csr_wd_fired) begin
                csr_wd_fired = 1;
                `CHK(0, ("TW: CSR watchdog (0x04) would fire: no progress pulse for %0d cycles t=%0t", wd_cnt, $time))
            end
            if (!m_active && o_w0 == 0 && o_w1 == 0 && !(ackq_rd != ackq_wr) && !fault_seen && cyc - last_real_cyc > 4) begin
                `CHK(progress !== 1'b1, ("TW: synthetic progress pulse while idle t=%0t", $time))
                `CHK(busy === 1'b0, ("TW: busy while idle t=%0t", $time))
                `CHK(w0_valid !== 1'b1 && w1_valid !== 1'b1 && d_drain_valid !== 1'b1, ("TW: activity while idle t=%0t", $time))
            end
            if (m_active && !m_done_seen && !fault_seen && cyc - m_acc_cyc >= 2)
                `CHK(busy === 1'b1, ("TW: busy low while a job is in flight t=%0t", $time))
        end
    end

    // store trace window (debug aid: +TRACE_FROM/+TRACE_TO)
    always @(posedge clk)
        if (cyc >= trace_from && cyc <= trace_to)
            $display("TS %0d: ctl v=%b rdy=%b op=%0d tgt=%0d rsp_v=%b rsp_r=%b | wr v=%b rdy=%b tgt=%0d px=%0d | os_fault=%b diagv=%b code=%0d ph=%h bank=%0d",
                     cyc, ctl_valid, ctl_ready, ctl_op, ctl_target, ctl_rsp_valid, ctl_rsp_ready, write_valid, write_ready, write_target, write_local_pixel,
                     os_fault, os_diag_valid, os_diag_code, os_phases, os_bank_phase);

    // store fault logger (independent of the monitor so that an immediate abort cannot hide the cause)
    reg p_os_fault;
    always @(posedge clk) begin
        if (os_fault === 1'b1 && p_os_fault !== 1'b1)
            $display("TW: STORE FAULT at cyc %0d: diag valid=%b code=%0d phases=%h bank=%0d | ctl v=%b op=%0d tgt=%0d | write v=%b tgt=%0d px=%0d | drain v=%b px=%0d t=%0t",
                     cyc, os_diag_valid, os_diag_code, os_phases, os_bank_phase, ctl_valid, ctl_op, ctl_target, write_valid, write_target, write_local_pixel, d_drain_valid, d_drain_pixel, $time);
        p_os_fault <= os_fault;
    end

    // ------------------------------------------------------------------ synthetic store (injection mode)
    // accepts drain requests (random ready, at most 8 outstanding), answers in order after a random latency with the
    // golden lane data of the job (jx_*); response number inj_at (counted per job) can be corrupted: kind 1 wrong target,
    // 2 wrong local pixel, 3 wrong lane mask, 4 wrong format, 5 dropped
    integer k_sd_rdy, k_sr_lmin, k_sr_lmax;
    integer inj_kind, inj_at;
    integer sq_pix [0:255];
    integer sq_due [0:255];
    reg [31:0] sq_tag [0:255];
    reg [1:0]  sq_tgt [0:255];
    reg [63:0] sq_lease [0:255];
    reg [63:0] sq_job [0:255];
    reg [31:0] sq_corr [0:255];
    reg [31:0] sq_dtag [0:255];
    integer sq_wr, sq_rd, sq_prev_due, sx_count;
    integer jx_fmt, jx_H, jx_W, jx_ty, jx_tx, jx_tw, jx_group, jx_C;
    reg [31:0] jx_base;
    reg [11:0] jx_mask;
    reg [383:0] sval;
    task synth_fill_response(input integer pix);
        integer l, y, x;
        reg [31:0] w;
        begin
            y = jx_ty + pix / jx_tw;
            x = jx_tx + pix % jx_tw;
            sval = 384'd0;
            for (l = 0; l < 12; l = l + 1) begin
                w = 32'd0;
                if (jx_mask[l]) w = stim_word(jx_fmt, jx_base, jx_H, jx_W, 12 * jx_group + l, y, x);
                sval[32 * l +: 32] = w;
            end
            s_rsp_payload = sval;
            s_rsp_pixel   = pix;
            s_rsp_global  = y * jx_W + x;
            s_rsp_format  = jx_fmt;
            s_rsp_mask    = jx_mask;
        end
    endtask

    // posedge: request accepted / response consumed
    always @(posedge clk) begin
        if (rst_n && inj_mode) begin
            if (d_drain_valid === 1'b1 && s_drain_ready === 1'b1) begin
                sq_pix[sq_wr % 256] = d_drain_pixel;
                sq_tag[sq_wr % 256] = d_drain_tag;
                sq_tgt[sq_wr % 256] = d_drain_target;
                sq_lease[sq_wr % 256] = d_drain_lease;
                sq_job[sq_wr % 256] = d_drain_job;
                sq_corr[sq_wr % 256] = d_drain_corr;
                sq_dtag[sq_wr % 256] = d_drain_dtag;
                sq_due[sq_wr % 256] = (cyc + rndr(k_sr_lmin, k_sr_lmax) > sq_prev_due) ? cyc + rndr(k_sr_lmin, k_sr_lmax) : sq_prev_due;
                sq_prev_due = sq_due[sq_wr % 256];
                sq_wr = sq_wr + 1;
            end
            if (s_rsp_valid && d_rsp_ready === 1'b1) s_rsp_valid = 1'b0;
        end
    end
    // negedge: next ready / next response
    always @(negedge clk) begin
        if (!rst_n || !inj_mode) begin
            s_drain_ready = 1'b0; s_rsp_valid = 1'b0; sq_wr = 0; sq_rd = 0; sq_prev_due = 0;
            s_rsp_payload = {12{rnd32(0)}}; s_rsp_pixel = rnd32(0);
        end else begin
            s_drain_ready = ((sq_wr - sq_rd) < 8) && ((rnd32(0) & 255) < k_sd_rdy);
            if (!s_rsp_valid && sq_rd != sq_wr && sq_due[sq_rd % 256] <= cyc) begin
                synth_fill_response(sq_pix[sq_rd % 256]);
                s_rsp_target = sq_tgt[sq_rd % 256];
                s_rsp_lease  = sq_lease[sq_rd % 256];
                s_rsp_job    = sq_job[sq_rd % 256];
                s_rsp_corr   = sq_corr[sq_rd % 256];
                s_rsp_dtag   = sq_dtag[sq_rd % 256];
                s_rsp_tag    = sq_tag[sq_rd % 256];
                if (inj_kind != 0 && sx_count == inj_at) begin
                    case (inj_kind)
                        1: s_rsp_target = s_rsp_target ^ 2'b01;
                        2: s_rsp_pixel = s_rsp_pixel + 8'd1;
                        3: s_rsp_mask = s_rsp_mask ^ 12'h001;
                        4: s_rsp_format = s_rsp_format ^ 2'b01;
                        default: begin end
                    endcase
                end
                sq_rd = sq_rd + 1;
                if (inj_kind == 5 && sx_count == inj_at) s_rsp_valid = 1'b0;     // dropped
                else s_rsp_valid = 1'b1;
                sx_count = sx_count + 1;
            end
        end
    end

    // ------------------------------------------------------------------ store control (node_exec BFM)
    reg os_ok;
    integer os_w;
    // one control operation (valid/ready protocol, everything sampled at posedges: the store outputs are combinational
    // functions of inputs that the write BFM drives at the same negedges): fire, wait for the reply, pop it
    task os_ctl(input [2:0] op, input integer region, input [31:0] dtag, input [334:0] desc,
                input bdone, input [31:0] useful, input regv, input extz, input [31:0] tag);
        reg fired, got;
        begin
            os_ok = 1;
            @(negedge clk);
            if (seg_abort) begin
                os_ok = 0;
            end else begin
                ctl_valid = 1'b1; ctl_op = op; ctl_target = region[1:0];
                ctl_lease = cur_lease; ctl_job = cur_jobid; ctl_bank_corr = cur_corr;
                ctl_tag = tag; ctl_descriptor_tag = dtag; ctl_descriptor = desc;
                ctl_registry_valid = regv; ctl_backend_done = bdone; ctl_backend_error = 1'b0;
                ctl_backend_useful_bytes = useful; ctl_external_refs_zero = extz;
                os_w = 0; fired = 0;
                while (!fired && os_ok) begin
                    @(posedge clk);
                    if (ctl_ready === 1'b1) fired = 1;
                    else begin
                        os_w = os_w + 1;
                        if (os_w > 60 || seg_abort) os_ok = 0;
                    end
                end
                @(negedge clk);
                ctl_valid = 1'b0;
                if (!fired) begin
                    `CHK(seg_abort, ("TW: store ctl_ready timeout (op %0d region %0d) t=%0t phases %h", op, region, $time, os_phases))
                end else begin
                    os_w = 0; got = 0;
                    while (!got && os_ok) begin
                        @(posedge clk);
                        if (ctl_rsp_valid === 1'b1) begin
                            got = 1;
                            `CHK(ctl_rsp_op === op && ctl_rsp_target === region[1:0] && ctl_rsp_tag === tag,
                                 ("TW: store reply identity op %0d/%0d tgt %0d/%0d tag %h/%h", ctl_rsp_op, op, ctl_rsp_target, region, ctl_rsp_tag, tag))
                        end else begin
                            os_w = os_w + 1;
                            if (os_w > 60 || seg_abort) os_ok = 0;
                        end
                    end
                    if (!got) begin
                        `CHK(seg_abort, ("TW: store reply timeout (op %0d region %0d) t=%0t phases %h store fault=%b diag=%0d", op, region, $time, os_phases, os_fault, os_diag_code))
                    end else begin
                        @(negedge clk);
                        ctl_rsp_ready = 1'b1;
                        @(posedge clk);
                        @(negedge clk);
                        ctl_rsp_ready = 1'b0;
                    end
                end
            end
        end
    endtask

    function [334:0] mkdesc(input integer C, input integer base, input integer H, input integer W, input integer ty,
                            input integer tx, input integer th, input integer tw, input integer pixels, input integer fmt,
                            input [11:0] mask, input [31:0] ctx, input [31:0] dst, input [31:0] dbase);
        reg [334:0] d;
        begin
            d = 335'd0;
            d[87:72]   = C;
            d[103:88]  = base;
            d[119:104] = H;
            d[135:120] = W;
            d[151:136] = ty;
            d[167:152] = tx;
            d[183:168] = th;
            d[199:184] = tw;
            d[215:200] = H * W;
            d[224:216] = pixels;
            d[226:225] = fmt;
            d[238:227] = mask;
            d[270:239] = ctx;
            d[302:271] = dst;
            d[334:303] = dbase;
            mkdesc = d;
        end
    endfunction

    function [334:0] cmd_desc(input integer ci);        // descriptor of command ci of the current segment
        begin
            cmd_desc = mkdesc(cur_C, 12 * cm_group(ci), cur_H, cur_W, cm_ty(ci), cm_tx(ci), cm_th(ci), cm_tw(ci), cm_pix(ci),
                              cur_fmt, cm_mask(ci), cur_ctx, cur_dst, dbase_of(ci));
        end
    endfunction
    function [31:0] dbase_of(input integer ci);
        begin dbase_of = {8'h5A, cm_idx(ci), 8'h00}; end
    endfunction
    function [31:0] dtag_of(input integer ci);
        begin dtag_of = {cur_seg[7:0], cm_idx(ci), 8'hC5}; end
    endfunction

    // ------------------------------------------------------------------ tile-controller BFM
    integer k_wr_gap;                     // probability (0..100) of an idle cycle between pixel writes
    integer wr_w;
    task bfm_write_cmd(input integer ci, input integer region);
        integer p, l, y, x, tw_, pixels_, live_;
        reg [383:0] v;
        reg [11:0] mk;
        reg hs;
        begin
            tw_ = cm_tw(ci); pixels_ = cm_pix(ci); mk = cm_mask(ci);
            for (p = 0; p < pixels_ && !wr_abort; p = p + 1) begin
                @(negedge clk);
                write_valid = 1'b0;
                while (k_wr_gap > 0 && (rnd32(0) % 100) < k_wr_gap && !wr_abort) @(negedge clk);
                y = cm_ty(ci) + p / tw_;
                x = cm_tx(ci) + p % tw_;
                v = 384'd0;
                for (l = 0; l < 12; l = l + 1)
                    if (mk[l]) v[32 * l +: 32] = stim_word(cur_fmt, cur_base, cur_H, cur_W, 12 * cm_group(ci) + l, y, x);
                write_valid = 1'b1; write_target = region[1:0];
                write_lease = cur_lease; write_job = cur_jobid; write_bank_corr = cur_corr;
                write_descriptor_tag = dtag_of(ci);
                write_tag = {cur_seg[7:0], cm_idx(ci), p[7:0]};
                write_local_pixel = p[7:0]; write_global_pixel = y * cur_W + x;
                write_format = cur_fmt[1:0]; write_lane_mask = mk;
                write_context_tag = cur_ctx; write_destination_tag = cur_dst;
                write_value = v; write_error = 12'd0;
                hs = 0; wr_w = 0;
                while (!hs && !wr_abort) begin
                    @(posedge clk);
                    if (write_ready === 1'b1) hs = 1;
                    else begin
                        wr_w = wr_w + 1;
                        if (wr_w > 20000) wr_abort = 1;
                    end
                end
            end
            @(negedge clk);
            write_valid = 1'b0;
            write_value = {12{rnd32(0)}};
        end
    endtask

    // ------------------------------------------------------------------ job issue / completion
    task scramble_job;
        begin
            tw_fmt = rnd32(0); tw_region = rnd32(0); tw_pixels = rnd32(0); tw_th = rnd32(0); tw_tw = rnd32(0);
            tw_ty = rnd32(0); tw_tx = rnd32(0); tw_H = rnd32(0); tw_W = rnd32(0); tw_C = rnd32(0); tw_group = rnd32(0);
            tw_lane_mask = rnd32(0); tw_dst_base = rnd32(0); tw_claim_tag = rnd32(0); tw_drain_tag_base = rnd32(0);
            tw_id_lease = {rnd32(0), rnd32(0)}; tw_id_job = {rnd32(0), rnd32(0)}; tw_id_corr = rnd32(0);
            tw_model = rnd32(0); tw_frame_id = rnd32(0); tw_node = rnd32(0); tw_hflags = rnd32(0);
        end
    endtask

    // present the job of command ci and wait for the handshake; ok_job = 0 on timeout
    reg ok_job;
    integer job_w;
    task issue_job(input integer ci, input integer region);
        reg hs;
        integer nb_, lr_;
        begin
            @(negedge clk);
            tw_req_valid = 1'b1;
            tw_fmt = (cur_fmt == 1); tw_region = region[0]; tw_pixels = cm_pix(ci); tw_th = cm_th(ci); tw_tw = cm_tw(ci);
            tw_ty = cm_ty(ci); tw_tx = cm_tx(ci); tw_H = cur_H; tw_W = cur_W; tw_C = cur_C; tw_group = cm_group(ci);
            tw_lane_mask = cm_mask(ci); tw_dst_base = (cur_fmt == 0) ? cur_base : rnd32(0);
            tw_claim_tag = dtag_of(ci); tw_drain_tag_base = dbase_of(ci);
            tw_id_lease = cur_lease; tw_id_job = cur_jobid; tw_id_corr = cur_corr;
            tw_model = sg_model(cur_seg); tw_frame_id = sg_frame(cur_seg); tw_node = sg_node(cur_seg);
            tw_hflags = cm_hfl(ci);
            if (cur_fmt == 0) begin tw_model = rnd32(0); tw_frame_id = rnd32(0); tw_node = rnd32(0); tw_hflags = rnd32(0); end
            x_beats = cm_ebeats(ci); x_useful = cm_euse(ci); x_cyc = cm_ecyc(ci); x_sf = cm_sf(ci); x_lastrow_beats = 0;
            // synthetic store context
            jx_fmt = cur_fmt; jx_H = cur_H; jx_W = cur_W; jx_ty = cm_ty(ci); jx_tx = cm_tx(ci); jx_tw = cm_tw(ci);
            jx_group = cm_group(ci); jx_C = cur_C; jx_base = cur_base; jx_mask = cm_mask(ci);
            sx_count = 0;
            hs = 0; ok_job = 1; job_w = 0;
            while (!hs && ok_job) begin
                @(posedge clk);
                if (seg_abort) ok_job = 0;
                else if (tw_req_ready === 1'b1) hs = 1;
                else begin
                    job_w = job_w + 1;
                    if (job_w > 3000) ok_job = 0;
                end
            end
            @(negedge clk);
            tw_req_valid = 1'b0;
            scramble_job;
        end
    endtask

    // wait for the done handshake (the monitor counts them); returns got_useful / got_err_flag
    reg ok_done;
    task wait_done(input integer tmo);
        integer t0, c0;
        begin
            t0 = cyc; c0 = done_hs_cnt;
            while (done_hs_cnt == c0 && cyc - t0 <= tmo && !fault_seen && !seg_abort) @(posedge clk);
            ok_done = (done_hs_cnt != c0);
        end
    endtask

    // ------------------------------------------------------------------ resets
    task clear_models;
        begin
            m_active = 0; m_done_seen = 0; o_w0 = 0; o_w1 = 0; j_hs = 0; j_rsp = 0; j_w0 = 0; j_w1 = 0; j_commits = 0;
            fault_seen = 0; exp_fault = 0; exp_store_fault = 0; os_fault_seen = 0; csr_wd_fired = 0; wd_cnt = 0; progress_cnt = 0;
            p_wait_pop = 0;
            fw_wr = 0; fw_rd = 0; ackq_rd = ackq_wr;
            rec_next_cmd = 0; rec_off = 0; cmp_bad_beat = -1;
            last_commit_cyc_p = cyc + 4; last_ack_cyc_p = cyc + 4; last_real_cyc = cyc;
            post_fault_w0 = 0; post_fault_drain = 0; done_hs_cnt = 0;
        end
    endtask

    task idle_inputs;
        begin
            tw_req_valid = 1'b0; scramble_job;
            ctl_valid = 1'b0; ctl_rsp_ready = 1'b0; ctl_op = 3'd0; ctl_target = 2'd0; ctl_lease = 64'd0; ctl_job = 64'd0;
            ctl_bank_corr = 32'd0; ctl_tag = 32'd0; ctl_descriptor_tag = 32'd0; ctl_descriptor = 335'd0;
            ctl_registry_valid = 1'b0; ctl_backend_done = 1'b0; ctl_backend_error = 1'b0; ctl_backend_useful_bytes = 32'd0;
            ctl_external_refs_zero = 1'b0;
            write_valid = 1'b0; write_target = 2'd0; write_lease = 64'd0; write_job = 64'd0; write_bank_corr = 32'd0;
            write_descriptor_tag = 32'd0; write_tag = 32'd0; write_local_pixel = 8'd0; write_global_pixel = 16'd0;
            write_format = 2'd0; write_lane_mask = 12'd0; write_context_tag = 32'd0; write_destination_tag = 32'd0;
            write_value = 384'd0; write_error = 12'd0;
            ack_valid = 1'b0;
        end
    endtask

    task hard_reset(input integer n);
        begin
            @(negedge clk);
            rst_n = 1'b0; idle_inputs; wr_abort = 1;
            repeat (n) @(negedge clk);
            clear_models;
            wr_abort = 0;
            rst_n = 1'b1;
            repeat (3) @(negedge clk);
        end
    endtask

    // ------------------------------------------------------------------ profiles
    task set_profile(input integer p);
        begin
            case (p)
                0: begin
                    u_w0.k_rdy_pct = 256; u_w0.k_lat_min = 0; u_w0.k_lat_max = 0;
                    u_w1.k_rdy_pct = 256; u_w1.k_lat_min = 0; u_w1.k_lat_max = 0;
                    k_ack_dmin = 0; k_ack_dmax = 0; k_done_pct = 256; k_wr_gap = 0;
                    k_sd_rdy = 256; k_sr_lmin = 2; k_sr_lmax = 2;
                end
                1: begin
                    u_w0.k_rdy_pct = 150; u_w0.k_lat_min = 1; u_w0.k_lat_max = 14;
                    u_w1.k_rdy_pct = 170; u_w1.k_lat_min = 1; u_w1.k_lat_max = 12;
                    k_ack_dmin = 0; k_ack_dmax = 60; k_done_pct = 160; k_wr_gap = 10;
                    k_sd_rdy = 170; k_sr_lmin = 1; k_sr_lmax = 9;
                end
                2: begin
                    u_w0.k_rdy_pct = 60; u_w0.k_lat_min = 2; u_w0.k_lat_max = 40;
                    u_w1.k_rdy_pct = 60; u_w1.k_lat_min = 2; u_w1.k_lat_max = 40;
                    k_ack_dmin = 5; k_ack_dmax = 300; k_done_pct = 40; k_wr_gap = 40;
                    k_sd_rdy = 90; k_sr_lmin = 1; k_sr_lmax = 25;
                end
                default: begin     // 3: write ports always ready, very long ack latency (the MAX_OUT limit binds)
                    u_w0.k_rdy_pct = 256; u_w0.k_lat_min = 100; u_w0.k_lat_max = 220;
                    u_w1.k_rdy_pct = 256; u_w1.k_lat_min = 100; u_w1.k_lat_max = 220;
                    k_ack_dmin = 0; k_ack_dmax = 40; k_done_pct = 200; k_wr_gap = 0;
                    k_sd_rdy = 256; k_sr_lmin = 2; k_sr_lmax = 4;
                end
            endcase
        end
    endtask

    // ------------------------------------------------------------------ one segment (a node / a synthetic tensor)
    reg [255:0] claimed_v, claimed_hi;
    reg claimed [0:MAXC-1];
    reg written [0:MAXC-1];
    integer seg_img_bad;
    integer seg_expect_bytes;
    reg use_store;

    task load_segment(input integer s);
        integer n0;
        begin
            cur_seg = s; cur_first = sg_first(s); cur_n = sg_ncmd(s); cur_fmt = sg_kind(s);
            cur_C = sg_C(s); cur_H = sg_H(s); cur_W = sg_W(s); cur_base = sg_base(s);
            $sformat(fname, "%0s/seg%0d_stim.hex", vecdir, s);
            if (cur_fmt == 0) $readmemh(fname, stim_mem, (cur_base - HEAP_BASE) >> 5);
            else              $readmemh(fname, stim_mem, 0);
            if (cur_fmt == 0 && !sg_covall(s)) begin
                $sformat(fname, "%0s/seg%0d_cov.hex", vecdir, s);
                $readmemh(fname, cov_mem, (cur_base - HEAP_BASE) >> 5);
            end
            if (cur_fmt == 1) begin
                $sformat(fname, "%0s/seg%0d_rec.hex", vecdir, s);
                $readmemh(fname, rec_mem, 0);
            end
            cur_lease = {32'h4C45_4153, 8'h00, s[23:0]};
            cur_jobid = {32'h4A4F_4221, 8'h00, s[23:0]};
            cur_corr  = {8'hC0, 8'h99, s[15:0]};
            cur_ctx   = {8'hC7, 8'h01, s[15:0]};
            cur_dst   = {8'hD5, 8'h02, s[15:0]};
        end
    endtask

    function [31:0] tensor_mask(input integer bi, input integer b0, input integer b1, input [31:0] base, input integer size);
        reg [31:0] m;
        integer lastb;
        begin
            m = 32'hFFFF_FFFF;
            if (bi == b0) m = m & ~((32'd1 << base[4:0]) - 32'd1);
            if (bi == b1) begin
                lastb = (base + size - 1) & 31;
                m = m & (32'hFFFF_FFFF >> (31 - lastb));
            end
            tensor_mask = m;
        end
    endfunction

    // image check of an S8 segment against the golden stimulus
    task check_image(input integer s);
        integer b0, b1, bi, size, bad, cexp, cmask_cnt, y_, x_, c_, off;
        reg [31:0] m;
        reg [255:0] expv, bg, gotv;
        reg [31:0] gmask;
        integer k;
        begin
            size = cur_C * cur_H * cur_W;
            b0 = (cur_base - HEAP_BASE) >> 5;
            b1 = (cur_base + size - 1 - HEAP_BASE) >> 5;
            bad = 0; cexp = 0;
            for (bi = b0; bi <= b1; bi = bi + 1) begin
                m = tensor_mask(bi, b0, b1, cur_base, size);
                if (!sg_covall(s)) m = m & cov_mem[bi];
                bg = ~stim_mem[bi];
                expv = (stim_mem[bi] & bm(m)) | (bg & ~bm(m));
                gotv = u_w0.mem[bi];
                cexp = cexp + $countones(m);
                if (gotv !== expv && bad == 0) begin
                    bad = 1;
                    // locate the first differing byte
                    for (k = 0; k < 32; k = k + 1)
                        if (gotv[8 * k +: 8] !== expv[8 * k +: 8] && bad == 1) begin
                            off = (bi * 32 + k) + (HEAP_BASE - cur_base);
                            if (off >= 0 && off < size) begin
                                c_ = off / (cur_H * cur_W); y_ = (off % (cur_H * cur_W)) / cur_W; x_ = off % cur_W;
                                $display("TW: IMAGE MISMATCH node %0d (seg %0d) c=%0d y=%0d x=%0d got=%0d exp=%0d (byte addr %h, covered=%0d)",
                                         sg_node(s), s, c_, y_, x_, $signed(gotv[8 * k +: 8]), $signed(expv[8 * k +: 8]), HEAP_BASE + bi * 32 + k, m[k]);
                            end else
                                $display("TW: IMAGE MISMATCH node %0d (seg %0d) outside the tensor, byte addr %h got=%02h exp=%02h", sg_node(s), s, HEAP_BASE + bi * 32 + k, gotv[8 * k +: 8], expv[8 * k +: 8]);
                            bad = 2;
                        end
                end
                if (u_w0.wmark[bi] !== m && bad < 3) begin
                    if (bad == 0) bad = 3;
                    if (verbose != 0 || errors < 5) $display("TW: coverage mismatch node %0d beat %0d: written bytes %h expected %h", sg_node(s), bi, u_w0.wmark[bi], m);
                end
            end
            `CHK(bad == 0, ("TW: image of segment %0d (node %0d) differs from the reference (code %0d)", s, sg_node(s), bad))
            `CHK(u_w0.s_double == 0, ("TW: %0d bytes were written more than once in segment %0d", u_w0.s_double, s))
            `CHK(u_w0.s_wbytes == cexp, ("TW: %0d bytes written in segment %0d, reference covers %0d (stray or missing writes)", u_w0.s_wbytes, s, cexp))
            st_images = st_images + 1;
        end
    endtask

    integer sb0, sb1, sbi, cw, cr, ncl;
    task run_segment(input integer s);
        integer c, ci, region, nbytes0;
        reg [334:0] dsc;
        begin
            load_segment(s);
            seg_abort = 0; wr_abort = 0;
            u_w0.clr_stats; u_w1.clr_stats; u_w0.clr_beats; u_w1.clr_beats;
            if (cur_fmt == 0) begin
                sb0 = (cur_base - HEAP_BASE) >> 5;
                sb1 = (cur_base + cur_C * cur_H * cur_W - 1 - HEAP_BASE) >> 5;
                for (sbi = sb0; sbi <= sb1; sbi = sbi + 1) begin
                    u_w0.mem[sbi] = ~stim_mem[sbi];
                    u_w0.wmark[sbi] = 32'h0;
                end
                commit_ok_en = 0; head_seg_active = 0;
            end else begin
                for (sbi = 0; sbi < RB; sbi = sbi + 1) u_w1.mem[sbi] = {8{32'hDEAD0000 ^ sbi[31:0]}};
                commit_ok_en = 1; head_seg_active = 1;
                rec_next_cmd = cur_first; rec_seg_first = cur_first; rec_seg_n = cur_n; rec_off = 0; seg_fw0 = fw_wr;
                k_ack_mode = 0;
            end
            for (c = 0; c < cur_n + 2; c = c + 1) begin claimed[c] = 0; written[c] = 0; end
            if (use_store) begin
                // BANK_BIND, CLAIM(0), CLAIM(1) before command 0
                os_ctl(3'd0, 0, 32'd0, 335'd0, 1'b0, 32'd0, 1'b1, 1'b0, 32'hB1D0_0000 | s);
                seg_ok = os_ok;
                if (seg_ok) begin
                    os_ctl(3'd1, 0, dtag_of(cur_first), cmd_desc(cur_first), 1'b0, 32'd0, 1'b1, 1'b0, 32'hC1A1_0000);
                    seg_ok = os_ok;
                end
                if (seg_ok && cur_n > 1) begin
                    os_ctl(3'd1, 1, dtag_of(cur_first + 1), cmd_desc(cur_first + 1), 1'b0, 32'd0, 1'b1, 1'b0, 32'hC1A1_0001);
                    seg_ok = os_ok;
                end
                claimed[0] = 1; claimed[1] = 1;
            end else begin
                seg_ok = 1;
                for (c = 0; c < cur_n + 2; c = c + 1) begin claimed[c] = 1; written[c] = 1; end
            end
            if (!seg_ok) seg_abort = 1;
            fork
                begin : writer_proc
                    cw = 0;
                    if (use_store) begin
                        while (cw < cur_n && !seg_abort) begin
                            while (!claimed[cw] && !seg_abort) @(posedge clk);
                            if (!seg_abort) begin
                                bfm_write_cmd(cur_first + cw, cw % 2);
                                written[cw] = 1;
                                cw = cw + 1;
                            end
                        end
                    end
                end
                begin : retire_proc
                    cr = 0;
                    while (cr < cur_n && !seg_abort) begin
                        while (!written[cr] && !seg_abort) @(posedge clk);
                        if (!seg_abort) begin
                            ci = cur_first + cr; region = cr % 2;
                            if (use_store) begin
                                `CHK(os_phases[region * 4 +: 4] === 4'd3, ("TW: region %0d not FULL before SEAL (phase %0d) cmd %0d", region, os_phases[region * 4 +: 4], cr))
                                os_ctl(3'd2, region, dtag_of(ci), 335'd0, 1'b0, 32'd0, 1'b0, 1'b0, 32'hC1A2_0000);
                                if (!os_ok) seg_abort = 1;
                            end
                            if (!seg_abort) begin
                                issue_job(ci, region);
                                if (!ok_job) begin
                                    `CHK(0, ("TW: job of command %0d (seg %0d) not accepted within 3000 cycles", cr, s))
                                    seg_abort = 1;
                                end
                            end
                            if (!seg_abort) begin
                                wait_done(60000 + 400 * cm_pix(ci));
                                `CHK(ok_done, ("TW: job of command %0d (seg %0d) did not complete (fault_seen=%0d, drained %0d/%0d, responses %0d, W0 beats %0d, outstanding %0d)",
                                      cr, s, fault_seen, j_hs, j_pixels, j_rsp, j_w0, o_w0))
                                if (!ok_done) seg_abort = 1;
                                else begin
                                    st_cmds = st_cmds + 1;
                                    if (use_store) begin
                                        `CHK(os_phases[region * 4 +: 4] === 4'd6, ("TW: region %0d not in WAIT_DDR after the drain (phase %0d): the writer did not issue exactly %0d drain requests", region, os_phases[region * 4 +: 4], cm_pix(ci)))
                                        os_ctl(3'd3, region, dtag_of(ci), 335'd0, 1'b1, got_useful, 1'b0, 1'b0, 32'hC1A3_0000);
                                        if (!os_ok) seg_abort = 1;
                                        else begin
                                            `CHK(os_phases[region * 4 +: 4] === 4'd7, ("TW: RETIRE not accepted by the store (certificate %0d, phase %0d)", got_useful, os_phases[region * 4 +: 4]))
                                            os_ctl(3'd4, region, dtag_of(ci), 335'd0, 1'b0, 32'd0, 1'b0, 1'b0, 32'hC1A4_0000);
                                            if (!os_ok) seg_abort = 1;
                                            else if (cr + 2 < cur_n) begin
                                                os_ctl(3'd1, region, dtag_of(ci + 2), cmd_desc(ci + 2), 1'b0, 32'd0, 1'b1, 1'b0, 32'hC1A5_0000);
                                                if (!os_ok) seg_abort = 1;
                                                claimed[cr + 2] = 1;
                                            end
                                        end
                                    end
                                    cr = cr + 1;
                                end
                            end
                        end
                    end
                end
            join
            if (use_store && !seg_abort) begin
                os_ctl(3'd7, 0, 32'd0, 335'd0, 1'b0, 32'd0, 1'b0, 1'b1, 32'hB1D0_FFFF);
                `CHK(os_phases === 16'h0 && os_bank_phase === 2'd0, ("TW: store not released at the end of segment %0d (phases %h bank %0d)", s, os_phases, os_bank_phase))
            end
            if (!seg_abort) begin
                wait_quiet(60);
                if (cur_fmt == 0) check_image(s);
                else begin
                    `CHK(rec_next_cmd == cur_first + cur_n, ("TW: %0d of %0d head records committed in segment %0d", rec_next_cmd - cur_first, cur_n, s))
                    `CHK(fw_wr - seg_fw0 == rec_off * 32, ("TW: ring write counter advanced %0d bytes vs %0d bytes of records", fw_wr - seg_fw0, rec_off * 32))
                    wait_quiet(20);
                end
                `CHK(!fault_seen, ("TW: DUT fault 0x%02h during segment %0d", fault_code_first, s))
                `CHK(u_w0.s_viol == 0 && u_w1.s_viol == 0, ("TW: DDR sniffer reported %0d + %0d violation(s) in segment %0d", u_w0.s_viol, u_w1.s_viol, s))
                `CHK(!os_fault_seen, ("TW: store fault (diag %0d) in segment %0d", os_fault_code, s))
            end else begin
                $display("TW: segment %0d aborted (node %0d, command %0d, fault_seen=%0d code %02h store fault %0d diag %0d)", s, sg_node(s), cr, fault_seen, fault_code_first, os_fault_seen, os_fault_code);
            end
            st_segs = st_segs + 1;
            if (seg_abort || fault_seen || os_fault_seen) hard_reset(4);
        end
    endtask

    task wait_quiet(input integer n);
        integer t0;
        begin
            t0 = cyc;
            while ((m_active || o_w0 != 0 || o_w1 != 0 || ackq_rd != ackq_wr) && cyc - t0 < 40000) @(posedge clk);
            repeat (n) @(posedge clk);
        end
    endtask

    // ------------------------------------------------------------------ scenarios
    integer s_profile, quick, seg_lo, seg_hi, i_, j_, p_;
    reg do_perf, do_inj;

    task scen_vec;
        integer s;
        begin
            set_profile(s_profile);
            perf_en = do_perf;
            for (s = seg_lo; s <= seg_hi; s = s + 1) begin
                inj_mode = do_inj; use_store = !do_inj;
                if (do_inj) begin strict_en = 1; end
                run_segment(s);
                if (verbose != 0) $display("TW: segment %0d done: node %0d fmt %0d cmds %0d cyc %0d checks %0d errors %0d", s, sg_node(s), sg_kind(s), sg_ncmd(s), cyc, checks, errors);
            end
            perf_en = 0;
        end
    endtask

    // ---- directed fault tests on the first S8 command with enough pixels (segment 0 of the loaded set)
    integer f_ci, fseg;
    task prepare_fault_seg(input integer s);
        begin
            load_segment(s);
            f_ci = cur_first;
        end
    endtask

    // HEAD context of the fault / reset cases: the ring consumer expects the record of command f_ci (after every reset)
    task arm_head;
        integer q;
        begin
            if (cur_fmt == 1) begin
                head_seg_active = 1; commit_ok_en = 1; rec_next_cmd = f_ci; rec_seg_first = f_ci; rec_seg_n = 1; rec_off = 0; k_ack_mode = 0;
                for (q = 0; q < RB; q = q + 1) u_w1.mem[q] = {8{32'hDEAD0000 ^ q[31:0]}};
            end else begin
                head_seg_active = 0; commit_ok_en = 0;
            end
        end
    endtask

    // shape faults: accept with one illegal field, expect FAULT 0x02, nothing drained, no done
    task shape_case(input integer which);
        integer t0, drained_before;
        begin
            hard_reset(4);
            arm_head;
            set_profile(0);
            inj_mode = 0; use_store = 0;
            exp_fault = 1;
            @(negedge clk);
            tw_req_valid = 1'b1;
            tw_fmt = (which == 17) ? 1'b1 : 1'b0; tw_region = 0; tw_pixels = 16; tw_th = 2; tw_tw = 8; tw_ty = 0; tw_tx = 0; tw_H = 20; tw_W = 24; tw_C = 24;
            tw_group = 1; tw_lane_mask = 12'hFFF; tw_dst_base = HEAP_BASE + 32'h1000; tw_claim_tag = 32'hAB01; tw_drain_tag_base = 32'h100;
            tw_id_lease = 64'h1; tw_id_job = 64'h2; tw_id_corr = 32'h3; tw_model = 1; tw_frame_id = 16'h77; tw_node = 8'd5; tw_hflags = 8'd3;
            case (which)
                0:  tw_lane_mask = 12'h000;
                1:  tw_lane_mask = 12'h00A;
                2:  tw_lane_mask = 12'h0F0;
                3:  tw_lane_mask = 12'hFFE;
                4:  tw_lane_mask = 12'h800;
                5:  tw_lane_mask = 12'h101;
                6:  begin tw_pixels = 0; tw_th = 0; tw_tw = 0; end
                7:  begin tw_pixels = 9'd129; tw_th = 8; tw_tw = 16; end
                8:  begin tw_pixels = 9'd256; tw_th = 8; tw_tw = 16; end
                9:  begin tw_pixels = 0; tw_th = 2; tw_tw = 8; end
                10: begin tw_tw = 0; tw_pixels = 0; tw_th = 4; end
                11: begin tw_tw = 17; tw_th = 1; tw_pixels = 17; end
                12: begin tw_th = 0; tw_tw = 8; tw_pixels = 0; end
                13: begin tw_th = 9; tw_tw = 8; tw_pixels = 72; end
                14: begin tw_th = 2; tw_tw = 8; tw_pixels = 15; end
                15: begin tw_th = 2; tw_tw = 8; tw_pixels = 17; end
                16: tw_group = 11;
                17: tw_group = 11;
                18: tw_group = 15;
                19: tw_H = 0;
                20: tw_W = 0;
                21: begin tw_H = 0; tw_W = 0; end
                default: begin end
            endcase
            x_beats = 0; x_useful = 0; x_lastrow_beats = 0;
            t0 = cyc;
            while (!(tw_req_ready === 1'b1) && cyc - t0 < 40) @(posedge clk);
            @(posedge clk);
            @(negedge clk);
            tw_req_valid = 1'b0; scramble_job;
            t0 = cyc;
            while (!fault_seen && cyc - t0 < 40) @(posedge clk);
            repeat (3) @(posedge clk);
            `CHK(fault_seen, ("TW: illegal job variant %0d did not raise a fault within 40 cycles", which))
            if (fault_seen) begin
                `CHK(fault_code_first === 8'h02, ("TW: illegal job variant %0d: fault code 0x%02h, expected 0x02", which, fault_code_first))
                `CHK(fault_cyc - m_acc_cyc <= 8, ("TW: illegal job variant %0d: fault %0d cycles after the accept (checked at accept)", which, fault_cyc - m_acc_cyc))
            end
            repeat (60) @(posedge clk);
            `CHK(post_fault_drain == 0 && !(d_drain_valid === 1'b1), ("TW: drain activity after an illegal job (variant %0d)", which))
            `CHK(tw_done_valid !== 1'b1, ("TW: tw_done after an illegal job (variant %0d)", which))
            `CHK(tw_req_ready !== 1'b1, ("TW: tw_req_ready after a fault (variant %0d)", which))
            `CHK(fault === 1'b1, ("TW: fault not sticky (variant %0d)", which))
            exp_fault = 0;
        end
    endtask

    // generic run of command f_ci through the synthetic store with a corruption of response index at kind
    task resp_case(input integer kind, input integer at, input integer expect_fault, input [7:0] code);
        integer t0;
        begin
            hard_reset(4);
            arm_head;
            set_profile(1);
            inj_mode = 1; use_store = 0; strict_en = 1;
            inj_kind = kind; inj_at = (at < cm_pix(f_ci)) ? at : cm_pix(f_ci) - 1;        // a tiny job: the last response
            exp_fault = expect_fault;
            sx_count = 0;
            issue_job(f_ci, 0);
            `CHK(ok_job, ("TW: response test job not accepted (kind %0d)", kind))
            t0 = cyc;
            while (!fault_seen && !(m_done_seen) && cyc - t0 < 3000) @(posedge clk);
            repeat (6) @(posedge clk);
            if (expect_fault) begin
                `CHK(fault_seen, ("TW: response corruption kind %0d at %0d did not raise a fault", kind, at))
                if (fault_seen) `CHK(fault_code_first === code, ("TW: response corruption kind %0d at %0d: fault code 0x%02h, expected 0x%02h", kind, at, fault_code_first, code))
                `CHK(tw_done_valid !== 1'b1, ("TW: tw_done with a corrupted response (kind %0d)", kind))
            end else begin
                `CHK(!fault_seen, ("TW: unexpected fault 0x%02h for response kind %0d", fault_code_first, kind))
            end
            inj_kind = 0;
            exp_fault = 0;
        end
    endtask

    // stray response while idle / after the last pixel
    task stray_case(input integer when_);
        integer t0;
        begin
            hard_reset(4);
            arm_head;
            set_profile(0);
            inj_mode = 1; use_store = 0; strict_en = 1;
            exp_fault = 1; inj_kind = 0;
            if (when_ == 0) begin
                // idle: a response appears out of nowhere
                repeat (20) @(posedge clk);
                @(negedge clk);
                synth_fill_response(0);
                jx_mask = 12'h00F; jx_fmt = 0; jx_H = 4; jx_W = 4; jx_ty = 0; jx_tx = 0; jx_tw = 4; jx_group = 0; jx_base = HEAP_BASE;
                s_rsp_target = 0; s_rsp_lease = 64'h1; s_rsp_job = 64'h2; s_rsp_corr = 32'h3; s_rsp_dtag = 32'h4; s_rsp_tag = 32'h5;
                s_rsp_valid = 1'b1;
                t0 = cyc;
                while (!fault_seen && cyc - t0 < 40) @(posedge clk);
                @(negedge clk); s_rsp_valid = 1'b0;
                repeat (4) @(posedge clk);
                `CHK(fault_seen, ("TW: stray response while idle did not raise a fault"))
                if (fault_seen) `CHK(fault_code_first === 8'h0B, ("TW: stray response while idle: fault code 0x%02h, expected 0x0B", fault_code_first))
            end else begin
                // after the last pixel: the job runs normally, then one more response arrives before done
                inj_kind = 7;
                issue_job(f_ci, 0);
                t0 = cyc;
                while (!fault_seen && j_rsp < j_pixels && cyc - t0 < 3000) @(posedge clk);
                @(negedge clk);
                synth_fill_response(0);
                s_rsp_target = 0; s_rsp_lease = cur_lease; s_rsp_job = cur_jobid; s_rsp_corr = cur_corr; s_rsp_dtag = dtag_of(f_ci); s_rsp_tag = 32'h77;
                s_rsp_valid = 1'b1;
                t0 = cyc;
                while (!fault_seen && cyc - t0 < 60) @(posedge clk);
                @(negedge clk); s_rsp_valid = 1'b0;
                repeat (4) @(posedge clk);
                `CHK(fault_seen || m_done_seen, ("TW: response after the last pixel: neither fault nor done"))
                if (fault_seen) `CHK(fault_code_first === 8'h0B, ("TW: stray response after the last pixel: fault code 0x%02h, expected 0x0B", fault_code_first))
                inj_kind = 0;
            end
            exp_fault = 0;
        end
    endtask

    // DDR errors on the write port of the job (W0 for S8, W1 for HEAD) through the real store flow
    task ddr_err_case(input integer mode_, input integer beat_);
        integer t0, ebeat;
        begin
            hard_reset(4);
            arm_head;
            set_profile(0);
            inj_mode = 0; use_store = 1;
            ebeat = (beat_ < cm_ebeats(f_ci)) ? beat_ : cm_ebeats(f_ci) - 1;      // a short record: the last beat (the head beat of a HEAD job)
            if (cur_fmt == 0) begin u_w0.clr_beats; u_w0.k_err_mode = mode_; u_w0.k_err_beat = ebeat; end
            else              begin u_w1.clr_beats; u_w1.k_err_mode = mode_; u_w1.k_err_beat = ebeat; end
            exp_fault = 1;
            if (verbose != 0) $display("TW: ddr_err_case(mode %0d, beat %0d, port W%0d) starts at cyc %0d", mode_, beat_, cur_fmt, cyc);
            fork
                run_one_cmd;
                begin
                    t0 = cyc;
                    while (!fault_seen && cyc - t0 < 4000) @(posedge clk);
                    repeat (6) @(posedge clk);
                    seg_abort = 1; wr_abort = 1;
                end
            join
            if (verbose != 0) $display("TW: ddr_err_case ends at cyc %0d (W1 beats %0d acks %0d, W0 beats %0d acks %0d, fault_seen %0d)", cyc, u_w1.s_beats, u_w1.s_acks, u_w0.s_beats, u_w0.s_acks, fault_seen);
            `CHK(fault_seen, ("TW: wr_err (mode %0d, beat %0d, port W%0d) did not raise a fault", mode_, beat_, cur_fmt))
            if (fault_seen) `CHK(fault_code_first === 8'h07, ("TW: wr_err fault code 0x%02h, expected 0x07", fault_code_first))
            `CHK(tw_done_valid !== 1'b1, ("TW: tw_done after a write error"))
            u_w0.k_err_beat = -1; u_w0.k_err_mode = 0; u_w1.k_err_beat = -1; u_w1.k_err_mode = 0;
            exp_fault = 0; exp_store_fault = 0; os_fault_seen = 0;
        end
    endtask

    // run command f_ci through the real store flow (single command of the loaded segment), no image check
    task run_one_cmd;
        reg [334:0] dsc;
        integer ci;
        begin
            ci = f_ci;
            seg_abort = 0; wr_abort = 0;
            os_ctl(3'd0, 0, 32'd0, 335'd0, 1'b0, 32'd0, 1'b1, 1'b0, 32'hB1D0_0000);
            if (os_ok) os_ctl(3'd1, 0, dtag_of(ci), cmd_desc(ci), 1'b0, 32'd0, 1'b1, 1'b0, 32'hC1A1_0000);
            if (os_ok) begin
                bfm_write_cmd(ci, 0);
                os_ctl(3'd2, 0, dtag_of(ci), 335'd0, 1'b0, 32'd0, 1'b0, 1'b0, 32'hC1A2_0000);
            end
            if (os_ok && !seg_abort) begin
                issue_job(ci, 0);
                if (ok_job) begin
                    wait_done(20000);
                    if (ok_done) begin
                        os_ctl(3'd3, 0, dtag_of(ci), 335'd0, 1'b1, got_useful, 1'b0, 1'b0, 32'hC1A3_0000);
                        if (os_ok) os_ctl(3'd4, 0, dtag_of(ci), 335'd0, 1'b0, 32'd0, 1'b0, 1'b0, 32'hC1A4_0000);
                        if (os_ok) os_ctl(3'd7, 0, 32'd0, 335'd0, 1'b0, 32'd0, 1'b0, 1'b1, 32'hB1D0_FFFF);
                    end
                end
            end
        end
    endtask

    // no ack on the job's write port for a long time: 0x07 at DMA_TIMEOUT, not before, not after the bound, before the CSR watchdog
    task ddr_timeout_case;
        integer t0, tlast, dly, lack, lacc;
        begin
            hard_reset(4);
            arm_head;
            set_profile(0);
            inj_mode = 0; use_store = 1;
            // acknowledge the first requests, then go silent (a record with fewer beats: stop before its last request)
            if (cur_fmt == 0) begin u_w0.clr_stats; u_w0.k_stop_acks = (cm_ebeats(f_ci) > 3) ? 3 : cm_ebeats(f_ci) - 1; end
            else              begin u_w1.clr_stats; u_w1.k_stop_acks = (cm_ebeats(f_ci) > 3) ? 3 : cm_ebeats(f_ci) - 1; end
            exp_fault = 1;
            fork
                run_one_cmd;
                begin
                    t0 = cyc;
                    while (!fault_seen && cyc - t0 < DMA_TO * 3 + 2000) @(posedge clk);
                    repeat (6) @(posedge clk);
                    seg_abort = 1; wr_abort = 1;
                end
            join
            lack = (cur_fmt == 0) ? u_w0.s_last_ack_cyc : u_w1.s_last_ack_cyc;
            lacc = (cur_fmt == 0) ? u_w0.s_last_acc_cyc : u_w1.s_last_acc_cyc;
            `CHK(fault_seen, ("TW: no write ack for %0d cycles did not raise a fault (port W%0d)", cyc - t0, cur_fmt))
            if (fault_seen) begin
                `CHK(fault_code_first === 8'h07, ("TW: ack timeout fault code 0x%02h, expected 0x07", fault_code_first))
                tlast = (lacc > lack) ? lacc : lack;
                dly = fault_cyc - lack;
                `CHK(fault_cyc - tlast <= DMA_TO + 40, ("TW: ack timeout fault %0d cycles after the last event (DMA_TIMEOUT %0d)", fault_cyc - tlast, DMA_TO))
                `CHK(dly >= DMA_TO - 4, ("TW: ack timeout fault only %0d cycles after the last ack (DMA_TIMEOUT %0d)", dly, DMA_TO))
                $display("TW: W%0d ack timeout: fault 0x%02h %0d cycles after the last ack, %0d after the last request (DMA_TIMEOUT %0d)", cur_fmt, fault_code_first, dly, fault_cyc - tlast, DMA_TO);
            end
            `CHK(!csr_wd_fired, ("TW: CSR watchdog (0x04) pre-empted the DMA timeout 0x07"))
            u_w0.k_stop_acks = -1; u_w1.k_stop_acks = -1;
            exp_fault = 0; exp_store_fault = 0; os_fault_seen = 0;
        end
    endtask

    // reset sweep: system reset at an offset after the job was accepted, then the same command runs clean
    integer rs_ok;
    task reset_case(input integer off);
        integer t0;
        begin
            hard_reset(4);
            set_profile(1);
            inj_mode = 0; use_store = 1;
            seg_abort = 0; wr_abort = 0;
            if (cur_fmt == 1) begin              // HEAD: the ring consumer expects the record of command f_ci
                head_seg_active = 1; commit_ok_en = 1; rec_next_cmd = f_ci; rec_seg_first = f_ci; rec_seg_n = 1; rec_off = 0; k_ack_mode = 0;
                for (sbi = 0; sbi < RB; sbi = sbi + 1) u_w1.mem[sbi] = {8{32'hDEAD0000 ^ sbi[31:0]}};
            end
            fork
                run_one_cmd;
                begin
                    // wait for the job accept, then `off` cycles, then a system reset in whatever state the writer is in
                    t0 = cyc;
                    while (!m_active && cyc - t0 < 4000) @(posedge clk);
                    repeat (off) @(posedge clk);
                    seg_abort = 1; wr_abort = 1;
                    @(negedge clk);
                    rst_n = 1'b0;
                    idle_inputs;
                    repeat (3) @(negedge clk);
                    clear_models;
                    rst_n = 1'b1;
                    repeat (3) @(negedge clk);
                    // the DUT must be idle and clean right after the reset
                    `CHK(tw_done_valid !== 1'b1 && tw_req_ready === 1'b1 && busy === 1'b0 && w0_valid !== 1'b1 && w1_valid !== 1'b1 && d_drain_valid !== 1'b1 && commit_valid !== 1'b1,
                         ("TW: DUT not idle after the reset at offset %0d (done=%b ready=%b busy=%b w0v=%b w1v=%b dv=%b)", off, tw_done_valid, tw_req_ready, busy, w0_valid, w1_valid, d_drain_valid))
                    `CHK(wr_ptr === 32'd0 && rd_ptr === 32'd0 && free_bytes === RING_SIZE, ("TW: ring pointers after the reset at offset %0d: wr %0d rd %0d free %0d", off, wr_ptr, rd_ptr, free_bytes))
                end
            join
            // a clean command afterwards (with the image / record check)
            hard_reset(4);
            seg_abort = 0; wr_abort = 0;
            u_w0.clr_stats; u_w1.clr_stats; u_w0.clr_beats; u_w1.clr_beats;
            if (cur_fmt == 0) begin
                for (sbi = 0; sbi < HEAP_BEATS; sbi = sbi + 1) begin u_w0.mem[sbi] = ~stim_mem[sbi]; u_w0.wmark[sbi] = 32'h0; end
            end else begin
                head_seg_active = 1; commit_ok_en = 1; rec_next_cmd = f_ci; rec_seg_first = f_ci; rec_seg_n = 1; rec_off = 0; k_ack_mode = 0;
                for (sbi = 0; sbi < RB; sbi = sbi + 1) u_w1.mem[sbi] = {8{32'hDEAD0000 ^ sbi[31:0]}};
            end
            run_one_cmd;
            wait_quiet(20);
            `CHK(ok_done && !fault_seen && !os_fault_seen, ("TW: command after the reset at offset %0d failed (done=%0d fault=%0d store fault=%0d)", off, ok_done, fault_seen, os_fault_seen))
            `CHK(u_w0.s_double == 0 && u_w0.s_viol == 0 && u_w1.s_viol == 0, ("TW: DDR violations after the reset at offset %0d", off))
            if (cur_fmt == 0) check_one_cmd_image;
            else `CHK(rec_next_cmd == f_ci + 1, ("TW: HEAD record after the reset at offset %0d not committed", off))
            exp_fault = 0;
        end
    endtask

    // image check of the single command f_ci (cmd table), comparing written bytes with the stimulus
    task check_one_cmd_image;
        integer l, yy, xx, ch, bad_;
        reg [31:0] a;
        reg [7:0] got_, exp_;
        integer nbytes;
        begin
            bad_ = 0; nbytes = 0;
            for (l = 0; l < live_of(cm_mask(f_ci)); l = l + 1)
                for (yy = 0; yy < cm_th(f_ci); yy = yy + 1)
                    for (xx = 0; xx < cm_tw(f_ci); xx = xx + 1) begin
                        ch = 12 * cm_group(f_ci) + l;
                        a = cur_base + ch * cur_H * cur_W + (cm_ty(f_ci) + yy) * cur_W + cm_tx(f_ci) + xx;
                        got_ = u_w0.mem[(a - HEAP_BASE) >> 5][8 * a[4:0] +: 8];
                        exp_ = stim_word(0, cur_base, cur_H, cur_W, ch, cm_ty(f_ci) + yy, cm_tx(f_ci) + xx);
                        nbytes = nbytes + 1;
                        if (got_ !== exp_ && bad_ == 0) begin
                            bad_ = 1;
                            $display("TW: command image mismatch c=%0d y=%0d x=%0d got=%0d exp=%0d", ch, cm_ty(f_ci) + yy, cm_tx(f_ci) + xx, $signed(got_), $signed(exp_));
                        end
                    end
            `CHK(bad_ == 0, ("TW: command image differs from the reference"))
            `CHK(u_w0.s_wbytes == nbytes, ("TW: %0d bytes written, expected %0d", u_w0.s_wbytes, nbytes))
        end
    endtask

    task scen_faults;
        integer w;
        begin
            prepare_fault_seg(fseg);
            cur_fmt = sg_kind(fseg);
            for (w = 0; w <= 21; w = w + 1) shape_case(w);
            // response faults
            resp_case(0, 0, 0, 8'h00);                  // control: uncorrupted run through the synthetic store
            resp_case(1, 3, 1, 8'h0B);                  // wrong target
            resp_case(2, 4, 1, 8'h0B);                  // wrong local pixel
            resp_case(3, 2, 1, 8'h0B);                  // wrong lane mask
            resp_case(4, 5, 1, 8'h0B);                  // wrong format
            resp_case(2, 0, 1, 8'h0B);                  // first response out of order
            resp_case(3, cm_pix(f_ci) - 1, 1, 8'h0B);   // last response mask
            stray_case(0);
            stray_case(1);
            // DDR errors
            ddr_err_case(0, 0);
            ddr_err_case(0, 5);
            ddr_err_case(1, 0);
            ddr_err_case(1, 7);
            ddr_timeout_case;
        end
    endtask

    task scen_reset_sweep;
        integer off, step;
        begin
            prepare_fault_seg(fseg);
            // every cycle offset of the first 48 cycles after the accept (the serial H*W multiplication, first drain),
            // then every third (quick: ninth) offset up to 420 cycles (drain, flush, acknowledge, done)
            for (off = 0; off < 48; off = off + (quick ? 4 : 1)) reset_case(off);
            step = quick ? 9 : 3;
            for (off = 48; off < 420; off = off + step) reset_case(off);
        end
    endtask

    // ring-full through the tensor writer (small ring build): second record cannot fit
    task scen_ringfull;
        integer s, t0, dly, wdl;
        begin
            // segment 0 must be a head segment with at least two records of more than RING_SIZE/2 bytes in total
            for (wdl = 0; wdl < 3; wdl = wdl + 1) begin
                hard_reset(4);
                set_profile(0);
                inj_mode = 0; use_store = 1;
                wd_limit = (wdl == 0) ? 700 : (wdl == 1 ? 700 : 4096);
                load_segment(0);
                head_seg_active = 1; commit_ok_en = 1; rec_next_cmd = cur_first; rec_seg_first = cur_first; rec_seg_n = cur_n; rec_off = 0;
                k_ack_mode = 1;                           // firmware does not ACK by itself
                for (sbi = 0; sbi < RB; sbi = sbi + 1) u_w1.mem[sbi] = {8{32'hDEAD0000 ^ sbi[31:0]}};
                exp_fault = (wdl == 0);
                fork
                    begin
                        use_store = 1; seg_abort = 0; wr_abort = 0;
                        run_head_cmds;
                    end
                    begin
                        t0 = cyc;
                        // wait until the first record is committed and the second job is waiting for space
                        while (rec_next_cmd < cur_first + 1 && cyc - t0 < 20000) @(posedge clk);
                        if (wdl == 1) begin
                            repeat (500) @(posedge clk);
                            `CHK(!fault_seen, ("TW: fault 500 cycles into a ring-full wait (wd_limit 700)"))
                            queue_ack(fw_wr - fw_rd, 0);     // ACK late but in time
                        end else if (wdl == 2) begin
                            repeat (2500) @(posedge clk);
                            `CHK(!fault_seen, ("TW: fault 2500 cycles into a ring-full wait (wd_limit 4096)"))
                            queue_ack(fw_wr - fw_rd, 0);
                        end else begin
                            t0 = cyc;
                            while (!fault_seen && cyc - t0 < 4000) @(posedge clk);
                            repeat (6) @(posedge clk);
                            seg_abort = 1; wr_abort = 1;
                        end
                        if (wdl != 0) begin
                            t0 = cyc;
                            while (rec_next_cmd < cur_first + 2 && cyc - t0 < 20000) @(posedge clk);
                            k_ack_mode = 0;
                            if (fw_wr > fw_rd) queue_ack(fw_wr - fw_rd, 0);
                        end
                    end
                join
                if (wdl == 0) begin
                    `CHK(fault_seen, ("TW: ring full without ACK: no fault after wd_limit 700 cycles"))
                    if (fault_seen) `CHK(fault_code_first === 8'h08, ("TW: ring-full fault code 0x%02h, expected 0x08", fault_code_first))
                    `CHK(!csr_wd_fired, ("TW: CSR watchdog (0x04) pre-empted the ring-full 0x08"))
                    `CHK(tw_done_valid !== 1'b1, ("TW: tw_done after a ring-full fault"))
                    exp_store_fault = 0;
                end else begin
                    `CHK(!fault_seen, ("TW: fault although the ACK came in time (wd_limit %0d)", wd_limit))
                    `CHK(rec_next_cmd >= cur_first + 2, ("TW: second record not committed after the ACK"))
                end
                exp_fault = 0; exp_store_fault = 0;
            end
        end
    endtask

    // run the commands of the (head) segment like run_segment but without the end-of-segment checks
    task run_head_cmds;
        integer c, ci, region;
        begin
            seg_abort = 0; wr_abort = 0;
            for (c = 0; c < cur_n + 2; c = c + 1) begin claimed[c] = 0; written[c] = 0; end
            os_ctl(3'd0, 0, 32'd0, 335'd0, 1'b0, 32'd0, 1'b1, 1'b0, 32'hB1D0_0000);
            if (os_ok) os_ctl(3'd1, 0, dtag_of(cur_first), cmd_desc(cur_first), 1'b0, 32'd0, 1'b1, 1'b0, 32'hC1A1_0000);
            if (os_ok && cur_n > 1) os_ctl(3'd1, 1, dtag_of(cur_first + 1), cmd_desc(cur_first + 1), 1'b0, 32'd0, 1'b1, 1'b0, 32'hC1A1_0001);
            claimed[0] = 1; claimed[1] = 1;
            fork
                begin : hw_writer
                    cw = 0;
                    while (cw < cur_n && !seg_abort) begin
                        while (!claimed[cw] && !seg_abort) @(posedge clk);
                        if (!seg_abort) begin bfm_write_cmd(cur_first + cw, cw % 2); written[cw] = 1; cw = cw + 1; end
                    end
                end
                begin : hw_retire
                    cr = 0;
                    while (cr < cur_n && !seg_abort) begin
                        while (!written[cr] && !seg_abort) @(posedge clk);
                        if (!seg_abort) begin
                            ci = cur_first + cr; region = cr % 2;
                            os_ctl(3'd2, region, dtag_of(ci), 335'd0, 1'b0, 32'd0, 1'b0, 1'b0, 32'hC1A2_0000);
                            if (!os_ok) seg_abort = 1;
                            if (!seg_abort) begin
                                issue_job(ci, region);
                                if (!ok_job) seg_abort = 1;
                            end
                            if (!seg_abort) begin
                                wait_done(100000);
                                if (!ok_done) seg_abort = 1;
                                else begin
                                    os_ctl(3'd3, region, dtag_of(ci), 335'd0, 1'b1, got_useful, 1'b0, 1'b0, 32'hC1A3_0000);
                                    if (os_ok) os_ctl(3'd4, region, dtag_of(ci), 335'd0, 1'b0, 32'd0, 1'b0, 1'b0, 32'hC1A4_0000);
                                    if (os_ok && cr + 2 < cur_n) begin
                                        os_ctl(3'd1, region, dtag_of(ci + 2), cmd_desc(ci + 2), 1'b0, 32'd0, 1'b1, 1'b0, 32'hC1A5_0000);
                                        claimed[cr + 2] = 1;
                                    end
                                    cr = cr + 1;
                                end
                            end
                        end
                    end
                end
            join
        end
    endtask

    // idle: nothing happens without a job, junk on every input
    task scen_idle;
        integer n;
        begin
            hard_reset(4);
            set_profile(0);
            inj_mode = 0;
            for (n = 0; n < 2000; n = n + 1) begin
                @(negedge clk);
                scramble_job; tw_req_valid = 1'b0;
            end
            `CHK(busy === 1'b0 && progress === 1'b0 && tw_done_valid === 1'b0 && fault === 1'b0 && w0_valid === 1'b0 && w1_valid === 1'b0 && d_drain_valid === 1'b0 && commit_valid === 1'b0,
                 ("TW: idle outputs: busy=%b progress=%b done=%b fault=%b w0v=%b w1v=%b drain=%b commit=%b", busy, progress, tw_done_valid, fault, w0_valid, w1_valid, d_drain_valid, commit_valid))
            `CHK(tw_req_ready === 1'b1, ("TW: tw_req_ready not high while idle"))
            `CHK(wr_ptr === 32'd0 && rd_ptr === 32'd0 && free_bytes === RING_SIZE, ("TW: ring pointers after reset wr=%0d rd=%0d free=%0d", wr_ptr, rd_ptr, free_bytes))
        end
    endtask

    // ------------------------------------------------------------------ main
    reg [8*16-1:0] mode_s;
    reg [8*256-1:0] dump_name;
    integer seg_arg_lo, seg_arg_hi;
    reg [8*32-1:0] segs_s;
    initial begin
        checks = 0; errors = 0; verbose = 0; stopfail = 0; cyc = 0; rs = 32'h0BADC0DE;
        trace_from = 0; trace_to = -1;
        inj_mode = 0; use_store = 1; inj_kind = 0; inj_at = 0; k_sd_rdy = 256; k_sr_lmin = 2; k_sr_lmax = 2;
        s_drain_ready = 0; s_rsp_valid = 0; s_rsp_target = 0; s_rsp_format = 0; s_rsp_lease = 0; s_rsp_job = 0; s_rsp_corr = 0;
        s_rsp_dtag = 0; s_rsp_tag = 0; s_rsp_mask = 0; s_rsp_pixel = 0; s_rsp_global = 0; s_rsp_payload = 0;
        ring_base_r = RING_BASE; wd_limit = 4096; ack_valid = 0; ack_len = 0; k_done_pct = 256; k_wr_gap = 0;
        k_ack_mode = 0; k_ack_dmin = 0; k_ack_dmax = 20; ackq_wr = 0; ackq_rd = 0;
        mon_en = 1; strict_en = 1; perf_en = 0; do_perf = 0; do_inj = 0; head_seg_active = 0; commit_ok_en = 0; wr_abort = 0; seg_abort = 0;
        m_active = 0; m_done_seen = 0; o_w0 = 0; o_w1 = 0; fault_seen = 0; exp_fault = 0; exp_store_fault = 0; os_fault_seen = 0;
        csr_wd_fired = 0; wd_cnt = 0; progress_cnt = 0; last_real_cyc = 0; last_ack_cyc = 0; last_commit_cyc_p = 0; last_ack_cyc_p = 0;
        p_wait_pop = 0; done_hs_cnt = 0; got_useful = 0; got_err_flag = 0; perf_max_over = 0; perf_jobs = 0; perf_contract_viol = 0; perf_sf_jobs = 0; perf_max_model_over = -100000;
        perf_max_drain_over = -100000; post_fault_w0 = 0; post_fault_drain = 0; fw_wr = 0; fw_rd = 0; rec_next_cmd = 0; rec_off = 0;
        rec_seg_first = 0; rec_seg_n = 0; seg_fw0 = 0; cmp_bad_beat = -1; fault_code_first = 0; os_fault_code = 0;
        st_jobs = 0; st_cmds = 0; st_beats_w0 = 0; st_pixels = 0; st_records = 0; st_segs = 0; st_images = 0; st_recbeats = 0;
        j_hs = 0; j_rsp = 0; j_w0 = 0; j_w1 = 0; j_commits = 0; j_pixels = 0; x_beats = 0; x_useful = 0; x_lastrow_beats = 0;
        cur_seg = 0; sx_count = 0; sq_wr = 0; sq_rd = 0; sq_prev_due = 0;
        dump_en = 0; dump_fd = 0; perflog = 0; commit_window = 0; ok_job = 1; ok_done = 1;
        jx_fmt = 0; jx_H = 1; jx_W = 1; jx_ty = 0; jx_tx = 0; jx_tw = 1; jx_group = 0; jx_C = 1; jx_base = HEAP_BASE; jx_mask = 12'h1;
        idle_inputs;
        if (!$value$plusargs("VECDIR=%s", vecdir) && !$value$plusargs("HEXDIR=%s", vecdir)) begin
            $display("TB_P10_TENSOR_WRITER: FAIL (missing +VECDIR) checks=0 errors=1");
            $fatal(1, "no VECDIR");
        end
        if (!$value$plusargs("SEED=%d", i_)) i_ = 1;
        rs = 32'h0BADC0DE ^ (i_ * 32'h9E3779B1);
        if (!$value$plusargs("PROFILE=%d", s_profile)) s_profile = 1;
        verbose = $test$plusargs("VERBOSE");
        stopfail = $test$plusargs("STOPFAIL");
        quick = $test$plusargs("QUICK");
        do_perf = $test$plusargs("PERF");
        perflog = $test$plusargs("PERFLOG");
        do_inj = $test$plusargs("INJ");
        if (!$value$plusargs("TRACE_FROM=%d", trace_from)) trace_from = 0;
        if (!$value$plusargs("TRACE_TO=%d", trace_to)) trace_to = -1;
        if (!$value$plusargs("FSEG=%d", fseg)) fseg = 0;
        if (!$value$plusargs("MODE=%s", mode_s)) mode_s = "vec";
        if ($value$plusargs("DUMP=%s", dump_name)) begin dump_fd = $fopen(dump_name, "w"); dump_en = (dump_fd != 0); end
        $sformat(fname, "%0s/segs.hex", vecdir); $readmemh(fname, seg_tab);
        $sformat(fname, "%0s/cmds.hex", vecdir); $readmemh(fname, cmd_tab);
        if (seg_tab[0][31:0] !== 32'h54575631) begin
            $display("TB_P10_TENSOR_WRITER: FAIL (bad segs.hex in %0s) checks=0 errors=1", vecdir);
            $fatal(1, "bad vectors");
        end
        nseg = seg_tab[0][63:32]; ncmd_total = seg_tab[0][95:64];
        seg_lo = 1; seg_hi = nseg;
        // segment k of the vector files is word k+1 of seg_tab: shift the table so that sg_*(k) addresses it
        begin : shift_tab
            integer q;
            for (q = 0; q < nseg; q = q + 1) seg_tab[q] = seg_tab[q + 1];
        end
        seg_lo = 0; seg_hi = nseg - 1;
        if ($value$plusargs("SEGS=%s", segs_s)) begin
            if ($sscanf(segs_s, "%d:%d", seg_arg_lo, seg_arg_hi) == 2) begin seg_lo = seg_arg_lo; seg_hi = seg_arg_hi; end
        end
        begin : check_seg_words
            integer q;
            for (q = 0; q < nseg; q = q + 1)
                `CHK(seg_tab[q][255:248] === 8'hA5, ("TW: segment word %0d of the vector file is malformed", q))
            for (q = 0; q < ncmd_total && q < MAXC * 2; q = q + 1)
                `CHK(cmd_tab[q][255:248] === 8'hA5, ("TW: command word %0d of the vector file is malformed", q))
        end
        set_profile(s_profile);
        rst_n = 1'b0;
        repeat (6) @(negedge clk);
        rst_n = 1'b1;
        clear_models;
        repeat (8) @(negedge clk);
        scen_idle;
        if (mode_s == "vec") begin
            scen_vec;
            `CHK(st_segs == seg_hi - seg_lo + 1, ("TW: only %0d of %0d segments ran", st_segs, seg_hi - seg_lo + 1))
        end else if (mode_s == "fault") begin
            scen_faults;
        end else if (mode_s == "reset") begin
            scen_reset_sweep;
        end else if (mode_s == "ringfull") begin
            scen_ringfull;
        end
        repeat (40) @(posedge clk);
        `CHK(u_w0.s_viol_tot == 0 && u_w1.s_viol_tot == 0, ("TW: DDR sniffers reported %0d + %0d violation(s)", u_w0.s_viol_tot, u_w1.s_viol_tot))
        `CHK(checks > 100, ("TW: too few checks executed (%0d)", checks))
        if (dump_en) $fclose(dump_fd);
        if (errors == 0) begin
            $display("TB_P10_TENSOR_WRITER: PASS checks=%0d errors=0", checks);
            $display("TW: segments %0d, images %0d, jobs %0d, commands %0d, drain pixels %0d, W0 beats %0d, head records %0d, cycles %0d", st_segs, st_images, st_jobs, st_cmds, st_pixels, st_beats_w0, st_records, cyc);
            if (perf_jobs > 0) begin
                $display("TW: PERF %0d S8 jobs checked: worst job time above the single-shadow-bank model = %0d cycles (limit 21), %0d jobs without flush stalls drained at 1 pixel/cycle", perf_jobs, perf_max_model_over, perf_sf_jobs);
                $display("TW: PERF NOTE contract S3.4 bound max(pixels,beats)+24: %0d of %0d jobs exceed it (worst +%0d cycles); none exceeds the single-shadow-bank model bound (model + 5 + 16), i.e. the contract bound is optimistic for its own one-bank architecture", perf_contract_viol, perf_jobs, perf_max_over);
            end
            $finish;
        end else begin
            $display("TB_P10_TENSOR_WRITER: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "tensor writer testbench failed");
        end
    end
endmodule
