`timescale 1ns/1ps
// tb_eits_p10_nonconv_exec - author smoke TB of eits_p10_nonconv_exec (MEAN36 slice, P12-07a).
//
// Vectors come from tools/nonconv_exec_vectors.py through +VECDIR=<dir> (nc_manifest.txt,
// nc_c<i>_in.hex, nc_c<i>_exp.hex); a missing plusarg or file is a FAIL.  The memory model is a
// same-author engine-master DDR model: random request-ready, random request->first-beat
// latency, random bubbles between beats, random write-ready and write-ack latency, in-order
// acks, abort input (models the ddr_mux abort on reset), deterministic wait knobs (request/write
// accept delay, first-beat latency, beat gaps, ack latency and spacing), a stray read beat
// injector and fault injection knobs.  It checks every request (address window, alignment,
// order, 16 beats / 12 for the last, at most two outstanding), every write beat (exactly three,
// address order, byte-enable mask all ones, at most the effective MAX_WR_OUT outstanding) and
// that no byte outside the destination tensor changes (full-memory compare against a reference
// image).  Global invariants (every cycle): no X on the control outputs, done implies busy,
// after a fault rd_ready/rq_valid/wq_valid/done are low and busy + the fault code are held.
//
// Plusargs: +VECDIR=<dir> (required), +SHORT (reduced sequence for the parameter-variant runs),
//           +LONG (heavy sweeps: negative byte at all 3456 positions, 1-cycle reset + restart at
//           every offset 0..419), +FAILFAST (stop at the first failed check, mutation runs).
// Build defines: NC_TMO / NC_WRMAX (DMA_TIMEOUT / MAX_WR_OUT of the DUT, defaults 1024 / 16: the
//           runner's --variants step rebuilds this TB with other values; every time constant of the
//           chained-wait tests is a fraction of NC_TMO), NC_NO_WHITEBOX (black-box build: the few
//           references to DUT-internal nets and the frontend injection tests are compiled out; every
//           implementation-dependent name is listed in the WB_* block below).
//
// Test map: T1 ideal memory (all vectors, cycle bound) / T2 S6 memory (cycle bounds <= 404 contract,
//   design bounds derived below) / T3 random memory profiles / T4 back-to-back / T5 request stall / T6 chained waits
//   (the timer clears on every progress event: spaced acks, accept + first beat, request pending while
//   beats trickle, write accept + ack, accept stall just below the limit) / T7 stray read beats (before
//   the first request, between requests, after the last beat) / N1 refused ops and geometry / N2 start
//   while busy, 2-cycle start pulse / N3 rd_error on every beat, wrong rd_last at every beat /
//   N4 time-outs (read, request, write ack, write accept) / N5 wr_err on every write, late wr_err /
//   N6 negative byte (all 32 lanes, every beat; all 3456 positions with +LONG) / N7 stray write completion /
//   N8 dp reset sweeps, 1-cycle reset + immediate restart / N9 immediate pop / N10 X on the hand-off
//   fields / N11 frontend defensive checks by injection (white-box).
//
// Self-checking, fixed seeds, prints "TB_P10_NONCONV_EXEC: PASS checks=N errors=0" or FAIL.
`ifndef NC_TMO
 `define NC_TMO 1024
`endif
`ifndef NC_WRMAX
 `define NC_WRMAX 16
`endif
module tb_eits_p10_nonconv_exec;
    localparam [31:0] HEAP = 32'h1000_0000;
    localparam integer MEMB = 8192;               // 64 pages of 4 KiB = 256 KiB window
    localparam integer MAXC = 40;
    localparam integer TMO    = `NC_TMO;
    localparam integer WRMAX  = `NC_WRMAX;
    localparam integer WRCAP  = (WRMAX < 1) ? 1 : ((WRMAX > 3) ? 3 : WRMAX);   // effective outstanding-write limit
    localparam integer TMO_E  = (TMO < 1) ? 1 : TMO;                           // effective time-out
    // time scales of the chained-wait tests (fractions of the time-out)
    localparam integer W_HALF = TMO_E / 2;
    localparam integer W_A    = (TMO_E * 58) / 100;      // 593 at 1024
    localparam integer W_B    = (TMO_E * 88) / 100;      // 901 at 1024
    localparam integer W_C    = TMO_E - 9;               // 1015 at 1024
    localparam integer W_G    = (TMO_E * 30) / 100;      // 307 at 1024
    // cycle bounds (start -> done_valid): contract estimate S7.4 and the design regression bounds
    localparam integer CYC_CONTRACT = 404;
    // Final 12-byte FE group at edge 336 (S6 adds up to 16). The shared byte RAM
    // packs the last beat's 20 preceding bytes; it is accepted 28 clocks after
    // that group, followed by the model ACK and the DONE register (3 or 14 clocks).
    // With just one slot, S6's serialized three accepts are at +2, +16, +30.
    localparam integer CYC_IDEAL_MAX = 336 + 28 + 3;
    localparam integer CYC_S6_MAX    = 336 + 16 + ((WRCAP == 1) ? 30 : 28) + 14;

    // ------------------------------------------------------------ white-box block
    // The only implementation-dependent names of this TB (DUT-internal nets).  NC_NO_WHITEBOX compiles
    // every use out, which leaves a pure port-level TB.
`ifndef NC_NO_WHITEBOX
    `define WB_RD_READY_Q  dut.rd_ready_q
    `define WB_S1_VALID_Q  dut.s1_valid_q
    `define WB_ST_Q        dut.st_q
    `define WB_OUT_CNT_Q   dut.out_cnt_q
    `define WB_EXP_TAG     dut.exp_tag
    `define WB_FE_VALID    dut.fe_out_valid
    `define WB_FE_GROUP    dut.fe_out_group
    `define WB_FE_MASK     dut.fe_out_mask
    `define WB_FE_TAG      dut.fe_out_tag
    `define WB_FE_ERROR    dut.fe_out_error
    `define WB_FE_FAULT    dut.fe_fault
    `define WB_FE_DONE     dut.fe_done
    `define WB_FE_BUSY     dut.fe_busy
    localparam [2:0] WB_ST_RUN = 3'd1;
`endif

    reg clk = 1'b0;
    always #5 clk = ~clk;
    reg rst_n = 1'b0;

    // ------------------------------------------------------------ DUT hookup
    reg         nc_start = 1'b0;
    reg [7:0]   nc_node = 8'd58;
    reg [3:0]   nc_op = 4'd3, nc_profile = 4'd5;
    reg [7:0]   nc_flags = 8'h02, nc_c = 8'd96, nc_cin = 8'd96;
    reg [9:0]   nc_h = 10'd1, nc_w = 10'd1, nc_in_h = 10'd6, nc_in_w = 10'd6;
    reg [31:0]  nc_src = HEAP, nc_dst = HEAP + 32'd4096, nc_srcb = 32'd0;
    reg [31:0]  nc_pw0 = 32'd0, nc_pw1 = 32'd0, nc_pw2 = 32'd0, nc_pw3 = 32'd0;
    reg [1:0]   nc_model = 2'd1;
    reg [15:0]  nc_fid = 16'd0;
    reg [839:0] nc_fcfg = 840'd0;
    reg         nc_done_ready = 1'b0;
    wire        nc_busy, nc_done_valid, nc_fault, nc_progress;
    wire [7:0]  nc_fault_code;
    wire        rq_valid;
    reg         rq_ready = 1'b0;
    wire [31:0] rq_addr;
    wire [7:0]  rq_beats;
    reg         rd_valid = 1'b0, rd_last = 1'b0, rd_error = 1'b0;
    wire        rd_ready;
    reg [255:0] rd_data = 256'd0;
    wire        wq_valid;
    reg         wq_ready = 1'b0;
    wire [31:0] wq_addr, wq_mask;
    wire [255:0] wq_data;
    wire        wq_last;
    reg         wr_done = 1'b0, wr_err = 1'b0;

    // Shared Numeric Domain wires (ADD)
    wire         nd_owner_cmd_valid, nd_owner_cmd_ready;
    wire [1:0]   nd_owner_cmd_op, nd_owner_cmd_producer;
    wire [63:0]  nd_owner_cmd_numeric_lease, nd_owner_cmd_job;
    wire [31:0]  nd_owner_cmd_tag;
    wire         nd_owner_cmd_registry_valid, nd_owner_cmd_quiescent;
    wire [511:0] nd_owner_cmd_reference_bundle;
    wire [6:0]   nd_owner_cmd_reference_available;
    wire         nd_owner_cmd_reference_valid;
    wire         add_join_drained;
    wire         nd_ctx_valid, nd_ctx_ready;
    wire [1:0]   nd_ctx_producer;
    wire [31:0]  nd_ctx_context_tag, nd_ctx_destination_lease_tag;
    wire [7:0]   nd_ctx_channels;
    wire [15:0]  nd_ctx_plane_elements;
    wire [2:0]   nd_rq_credits_used;
    wire         nd_rq_fault, nd_rq_coh_fault;
    wire         add_rq_req_valid, add_rq_req_ready;
    wire [1:0]   add_rq_req_kind;
    wire [31:0]  add_rq_req_transaction_tag, add_rq_req_source_tag;
    wire [11:0]  add_rq_req_lane_mask;
    wire [15:0]  add_rq_req_pixel_index;
    wire [7:0]   add_rq_req_channel_base;
    wire [383:0] add_rq_req_acc;
    wire [287:0] add_rq_req_multiplier;
    wire [71:0]  add_rq_req_shift;
    wire [11:0]  add_rq_req_relu, add_rq_req_source_error;
    wire         add_rq_rsp_valid, add_rq_rsp_ready;
    wire [189:0] add_rq_rsp_metadata;
    wire [383:0] add_rq_rsp_payload;
    wire [11:0]  add_rq_rsp_error;

    eits_shared_numeric_domain u_nd (
        .clk(clk), .rst_n(rst_n), .guard_failed(1'b0), .guard_kill(1'b0),
        .mac_ctx_valid(1'b0), .mac_ctx_ready(), .mac_ctx_bias(384'd0),
        .mac_in_valid(1'b0), .mac_in_ready(), .mac_in_activation(1536'd0), .mac_in_weight(1536'd0),
        .mac_in_first(1'b0), .mac_in_last(1'b0), .mac_in_tag(32'd0),
        .mac_out_valid(), .mac_out_ready(1'b1), .mac_out_acc(), .mac_out_error(),
        .mac_out_lane_tag(), .mac_out_tag(), .mac_busy(), .mac_coherence_fault(),
        .candidate_mac_ctx_ready(), .candidate_mac_in_ready(), .candidate_mac_out_valid(),
        .owner_cmd_valid(nd_owner_cmd_valid), .owner_cmd_ready(nd_owner_cmd_ready),
        .owner_cmd_op(nd_owner_cmd_op), .owner_cmd_producer(nd_owner_cmd_producer),
        .owner_cmd_numeric_lease(nd_owner_cmd_numeric_lease), .owner_cmd_job(nd_owner_cmd_job),
        .owner_cmd_tag(nd_owner_cmd_tag), .owner_cmd_registry_valid(nd_owner_cmd_registry_valid),
        .owner_cmd_quiescent(nd_owner_cmd_quiescent),
        .owner_cmd_reference_bundle(nd_owner_cmd_reference_bundle),
        .owner_cmd_reference_available(nd_owner_cmd_reference_available),
        .owner_cmd_reference_valid(nd_owner_cmd_reference_valid),
        .conv_join_drained(1'b1), .add_join_drained(add_join_drained), .lif_join_drained(1'b1),
        .ctx_valid(nd_ctx_valid), .ctx_ready(nd_ctx_ready),
        .ctx_producer(nd_ctx_producer), .ctx_context_tag(nd_ctx_context_tag),
        .ctx_destination_lease_tag(nd_ctx_destination_lease_tag),
        .ctx_channels(nd_ctx_channels), .ctx_plane_elements(nd_ctx_plane_elements),
        .candidate_ctx_ready(), .rq_upstream_fault(1'b0),
        .owner_valid(), .owner_producer(), .owner_numeric_lease(), .owner_job(),
        .owner_command_tag(), .owner_reference_bundle(), .owner_reference_available(), .owner_reference_valid(),
        .published_ctx_valid(), .published_ctx_producer(), .published_context_tag(),
        .published_destination_lease_tag(), .published_channels(), .published_plane_elements(),
        .rq_credits_used(nd_rq_credits_used), .rq_empty(), .rq_fault(nd_rq_fault), .rq_coherence_fault(nd_rq_coh_fault),
        .rq_diagnostic_valid(), .rq_diagnostic_code(), .rq_diagnostic_transaction_tag(),
        .rq_diagnostic_context_tag(), .rq_diagnostic_source_tag(), .rq_diagnostic_lane_error(),
        .conv_rq_req_valid(1'b0), .conv_rq_req_ready(), .conv_rq_candidate_req_ready(),
        .conv_rq_req_kind(2'd0), .conv_rq_req_transaction_tag(32'd0), .conv_rq_req_source_tag(32'd0),
        .conv_rq_req_lane_mask(12'd0), .conv_rq_req_pixel_index(16'd0), .conv_rq_req_channel_base(8'd0),
        .conv_rq_req_acc(384'd0), .conv_rq_req_multiplier(288'd0), .conv_rq_req_shift(72'd0),
        .conv_rq_req_relu(12'd0), .conv_rq_req_source_error(12'd0),
        .conv_rq_candidate_rsp_valid(), .conv_rq_rsp_valid(), .conv_rq_rsp_ready(1'b0),
        .conv_rq_rsp_metadata(), .conv_rq_rsp_payload(), .conv_rq_rsp_error(),
        .add_rq_req_valid(add_rq_req_valid), .add_rq_req_ready(add_rq_req_ready), .add_rq_candidate_req_ready(),
        .add_rq_req_kind(add_rq_req_kind), .add_rq_req_transaction_tag(add_rq_req_transaction_tag),
        .add_rq_req_source_tag(add_rq_req_source_tag), .add_rq_req_lane_mask(add_rq_req_lane_mask),
        .add_rq_req_pixel_index(add_rq_req_pixel_index), .add_rq_req_channel_base(add_rq_req_channel_base),
        .add_rq_req_acc(add_rq_req_acc), .add_rq_req_multiplier(add_rq_req_multiplier),
        .add_rq_req_shift(add_rq_req_shift), .add_rq_req_relu(add_rq_req_relu),
        .add_rq_req_source_error(add_rq_req_source_error),
        .add_rq_candidate_rsp_valid(), .add_rq_rsp_valid(add_rq_rsp_valid), .add_rq_rsp_ready(add_rq_rsp_ready),
        .add_rq_rsp_metadata(add_rq_rsp_metadata), .add_rq_rsp_payload(add_rq_rsp_payload), .add_rq_rsp_error(add_rq_rsp_error),
        .lif_rq_req_valid(1'b0), .lif_rq_req_ready(), .lif_rq_candidate_req_ready(),
        .lif_rq_req_kind(2'd0), .lif_rq_req_transaction_tag(32'd0), .lif_rq_req_source_tag(32'd0),
        .lif_rq_req_lane_mask(12'd0), .lif_rq_req_pixel_index(16'd0), .lif_rq_req_channel_base(8'd0),
        .lif_rq_req_acc(384'd0), .lif_rq_req_multiplier(288'd0), .lif_rq_req_shift(72'd0),
        .lif_rq_req_relu(12'd0), .lif_rq_req_source_error(12'd0),
        .lif_rq_candidate_rsp_valid(), .lif_rq_rsp_valid(), .lif_rq_rsp_ready(1'b0),
        .lif_rq_rsp_metadata(), .lif_rq_rsp_payload(), .lif_rq_rsp_error(),
        .owner_obs_W(), .owner_obs_O(), .owner_obs_local_sticky(), .owner_obs_current_code(),
        .owner_obs_record_origin(), .owner_obs_record_available(), .owner_obs_transaction_tag(),
        .owner_obs_context_tag(), .owner_obs_source_tag(), .owner_obs_destination_tag(), .owner_obs_lane_error(),
        .owner_obs_reference_valid(), .owner_obs_reference_available(), .owner_obs_reference_bundle(),
        .rq_obs_W(), .rq_obs_O(), .rq_obs_local_sticky(), .rq_obs_current_code(),
        .rq_obs_record_origin(), .rq_obs_record_available(), .rq_obs_transaction_tag(),
        .rq_obs_context_tag(), .rq_obs_source_tag(), .rq_obs_destination_tag(), .rq_obs_lane_error(),
        .rq_obs_reference_valid(), .rq_obs_reference_available(), .rq_obs_reference_bundle(),
        .owner_resolved_reference_valid(1'b0), .owner_resolved_reference_available(7'd0), .owner_resolved_reference_bundle(512'd0),
        .rq_resolved_reference_valid(1'b0), .rq_resolved_reference_available(7'd0), .rq_resolved_reference_bundle(512'd0),
        .owner_obs_command_record_valid(), .owner_obs_command_op(), .owner_obs_command_producer(),
        .owner_obs_command_numeric_lease(), .owner_obs_command_job(), .owner_obs_command_tag(),
        .owner_obs_command_registry_valid(), .owner_obs_command_quiescent(),
        .owner_obs_command_reference_bundle(), .owner_obs_command_reference_available(),
        .owner_obs_command_reference_valid(), .published_mac_context_valid()
    );

    eits_p10_nonconv_exec #(.DMA_TIMEOUT(TMO), .MAX_WR_OUT(WRMAX)) dut (
        .clk(clk), .rst_n(rst_n),
        .nc_start(nc_start), .nc_node(nc_node), .nc_op(nc_op), .nc_profile(nc_profile),
        .nc_c(nc_c), .nc_h(nc_h), .nc_w(nc_w), .nc_cin(nc_cin), .nc_in_h(nc_in_h),
        .nc_in_w(nc_in_w), .nc_src_a_base(nc_src), .nc_dst_base(nc_dst),
        .nc_flags(nc_flags), .nc_src_b_base(nc_srcb), .nc_param_w0(nc_pw0),
        .nc_param_w1(nc_pw1), .nc_param_w2(nc_pw2), .nc_param_w3(nc_pw3),
        .nc_model(nc_model), .nc_frame_id(nc_fid), .nc_frame_cfg(nc_fcfg),
        .nc_busy(nc_busy), .nc_done_valid(nc_done_valid), .nc_done_ready(nc_done_ready),
        .nc_fault(nc_fault), .nc_fault_code(nc_fault_code), .nc_progress(nc_progress),
        .rq_valid(rq_valid), .rq_ready(rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data), .rd_last(rd_last),
        .rd_error(rd_error),
        .wq_valid(wq_valid), .wq_ready(wq_ready), .wq_addr(wq_addr), .wq_data(wq_data),
        .wq_mask(wq_mask), .wq_last(wq_last), .wr_done(wr_done), .wr_err(wr_err),
        .nd_owner_cmd_valid(nd_owner_cmd_valid), .nd_owner_cmd_ready(nd_owner_cmd_ready),
        .nd_owner_cmd_op(nd_owner_cmd_op), .nd_owner_cmd_producer(nd_owner_cmd_producer),
        .nd_owner_cmd_numeric_lease(nd_owner_cmd_numeric_lease), .nd_owner_cmd_job(nd_owner_cmd_job),
        .nd_owner_cmd_tag(nd_owner_cmd_tag), .nd_owner_cmd_registry_valid(nd_owner_cmd_registry_valid),
        .nd_owner_cmd_quiescent(nd_owner_cmd_quiescent), .nd_owner_cmd_reference_bundle(nd_owner_cmd_reference_bundle),
        .nd_owner_cmd_reference_available(nd_owner_cmd_reference_available), .nd_owner_cmd_reference_valid(nd_owner_cmd_reference_valid),
        .add_join_drained(add_join_drained),
        .nd_ctx_valid(nd_ctx_valid), .nd_ctx_ready(nd_ctx_ready), .nd_ctx_producer(nd_ctx_producer),
        .nd_ctx_context_tag(nd_ctx_context_tag), .nd_ctx_destination_lease_tag(nd_ctx_destination_lease_tag),
        .nd_ctx_channels(nd_ctx_channels), .nd_ctx_plane_elements(nd_ctx_plane_elements),
        .nd_rq_credits_used(nd_rq_credits_used), .nd_rq_fault(nd_rq_fault), .nd_rq_coh_fault(nd_rq_coh_fault),
        .add_rq_req_valid(add_rq_req_valid), .add_rq_req_ready(add_rq_req_ready),
        .add_rq_req_kind(add_rq_req_kind), .add_rq_req_transaction_tag(add_rq_req_transaction_tag),
        .add_rq_req_source_tag(add_rq_req_source_tag), .add_rq_req_lane_mask(add_rq_req_lane_mask),
        .add_rq_req_pixel_index(add_rq_req_pixel_index), .add_rq_req_channel_base(add_rq_req_channel_base),
        .add_rq_req_acc(add_rq_req_acc), .add_rq_req_multiplier(add_rq_req_multiplier),
        .add_rq_req_shift(add_rq_req_shift), .add_rq_req_relu(add_rq_req_relu),
        .add_rq_req_source_error(add_rq_req_source_error),
        .add_rq_rsp_valid(add_rq_rsp_valid), .add_rq_rsp_ready(add_rq_rsp_ready),
        .add_rq_rsp_metadata(add_rq_rsp_metadata), .add_rq_rsp_payload(add_rq_rsp_payload),
        .add_rq_rsp_error(add_rq_rsp_error)
    );

    // ------------------------------------------------------------ bookkeeping
    integer checks = 0, errors = 0;
    reg failfast = 1'b0;
    reg lite = 1'b0, long_run = 1'b0;                // +SHORT / +LONG
    task chk(input cond, input [8*80-1:0] msg);
        begin
            checks = checks + 1;
            if (cond !== 1'b1) begin
                errors = errors + 1;
                if (errors <= 60) $display("FAIL: %0s (t=%0t)", msg, $time);
                if (errors == 61) $display("FAIL: further failures are counted but not printed");
                if (failfast) begin
                    $display("TB_P10_NONCONV_EXEC: FAIL checks=%0d errors=%0d", checks, errors);
                    $fatal(1, "failfast");
                end
            end
        end
    endtask

    function [31:0] xr(input [31:0] x);
        reg [31:0] y;
        begin
            y = x ^ (x << 13); y = y ^ (y >> 17); y = y ^ (y << 5);
            xr = y;
        end
    endfunction

    // ------------------------------------------------------------ memory model
    reg [255:0] mem  [0:MEMB-1];
    reg [255:0] refm [0:MEMB-1];
    reg [255:0] tin  [0:107];
    reg [255:0] texp [0:2];
    reg [255:0] sv_dst [0:2];                      // the garbage of the destination beats (fast restore)
    integer cs_src [0:MAXC-1];
    integer cs_dst [0:MAXC-1];
    reg [8*24-1:0] cs_name [0:MAXC-1];
    integer ncases;
    reg [8*200-1:0] vecdir;

    // profile knobs (percent / cycles)
    integer p_rq = 100, p_lat_min = 0, p_lat_max = 0, p_gap = 0;
    integer p_wq = 100, p_ack_min = 1, p_ack_max = 1;
    integer rq_block = 0;                          // 1: never accept requests
    integer wq_block = 0;                          // 1: never accept a write beat
    // deterministic wait knobs (-1 / 0 = the random behaviour of the profile)
    integer rq_dw1 = -1, rq_dw2 = -1;              // cycles rq_valid must be high before rq_ready: every request / the second one only
    integer wq_dw = -1;                            // same for the write channel
    integer ack_space = 1;                         // minimum spacing of the write acknowledges
    integer gap_fixed = 0, gap_first_n = 0;        // fixed bubbles after each of the first gap_first_n beats
    // injection knobs (-1 = off)
    integer inj_err_at = -1, inj_last_at = -1, inj_stall_at = -1;
    integer inj_wrerr_at = -1, inj_noack_at = -1;
    reg     abort_mem = 1'b0;
    reg     stray_pend = 1'b0, stray_on = 1'b0, stray_taken = 1'b0;
    integer t_stray = 0;

    // run bookkeeping
    reg [31:0] cur_src, cur_dst;
    integer cyc = 0;
    integer q_wp, q_rp, q_cnt, bcur, gap_left, beats_given, rq_total, rd_beats;
    integer a_wp, a_rp, a_cnt, last_ack_t, wr_total, wr_acks, wr_ack_pend_err;
    reg [31:0] q_addr [0:63];
    integer    q_n [0:63];
    integer    q_t [0:63];
    integer    a_t [0:63];
    reg        a_e [0:63];
    integer    a_i [0:63];
    reg [31:0] rs_rd = 32'h1357_9BDF, rs_wr = 32'h2468_ACE1, rs_mem = 32'hDEAD_BEEF, rs_misc = 32'h0F0F_1234;
    integer last_prog_cyc, max_gap, prog_count;
    integer t_err_taken, t_fault_seen, t_wq_first, rq_vcnt, wq_vcnt;
    reg     fault_seen_q;
    reg [7:0] fcode_seen;
    reg [31:0] prv_rq_addr, prv_wq_addr;
    reg [7:0]  prv_rq_beats;
    reg [255:0] prv_wq_data;
    reg        prv_rq_v, prv_rq_r, prv_wq_v, prv_wq_r, prv_done_v, prv_done_r;
    reg        mon_en = 1'b0;                      // protocol monitors on
    reg        gmon_en = 1'b0;                     // global invariants on (after the first reset)
    integer    t_last_ddr;
    reg        inj_stray = 1'b0, inj_stray_err = 1'b0, inj_late_err = 1'b0, late_err_q = 1'b0;

    always @(posedge clk) begin : model
        integer lat, k;
        cyc = cyc + 1;
        // ---- global invariants (every cycle, also during reset sweeps)
        if (gmon_en) begin
            chk((^{nc_busy, nc_done_valid, nc_fault, nc_progress, rq_valid, rd_ready, wq_valid, nc_fault_code}) !== 1'bx,
                "no X on the control outputs");
            if (nc_done_valid === 1'b1) chk(nc_busy === 1'b1 && nc_fault === 1'b0, "done implies busy and no fault");
            if (nc_fault === 1'b1)
                chk(rd_ready === 1'b0 && rq_valid === 1'b0 && wq_valid === 1'b0 && nc_done_valid === 1'b0 && nc_busy === 1'b1,
                    "fault: no DDR activity, no done, busy held");
            if (nc_fault === 1'b0) chk(nc_fault_code === 8'd0, "fault code is 0 without a fault");
            if (nc_fault === 1'b1 && fault_seen_q === 1'b1) chk(nc_fault_code === fcode_seen, "fault code stable");
        end
        if (abort_mem) begin
            q_wp = 0; q_rp = 0; q_cnt = 0; bcur = 0; gap_left = 0;
            a_wp = 0; a_rp = 0; a_cnt = 0;
            // the per-run counters restart with the reset (a job may start in the first cycle after it)
            beats_given = 0; rq_total = 0; rd_beats = 0; wr_total = 0; wr_acks = 0; last_ack_t = cyc;
            max_gap = 0; prog_count = 0; last_prog_cyc = cyc; fault_seen_q = 1'b0; t_fault_seen = 0;
            t_err_taken = 0; t_last_ddr = cyc; t_wq_first = 0; rq_vcnt = 0; wq_vcnt = 0;
            stray_on = 1'b0;
            rd_valid <= 1'b0; rd_last <= 1'b0; rd_error <= 1'b0;
            wr_done <= 1'b0; wr_err <= 1'b0;
            prv_rq_v = 1'b0; prv_wq_v = 1'b0; prv_done_v = 1'b0;
        end else begin
            // ---- stability monitors (the DUT may drop valid on a fault: skipped then)
            if (mon_en && !fault_seen_q) begin
                if (prv_rq_v && !prv_rq_r)
                    chk(rq_valid && rq_addr == prv_rq_addr && rq_beats == prv_rq_beats, "rq payload stable");
                if (prv_wq_v && !prv_wq_r)
                    chk(wq_valid && wq_addr == prv_wq_addr && wq_data == prv_wq_data, "wq payload stable");
                if (prv_done_v && !prv_done_r) chk(nc_done_valid, "done_valid held until popped");
                if (nc_done_valid) chk(nc_busy, "busy while done pending");
                if (rd_beats >= 108) chk(!rd_ready, "rd_ready low after the last beat was taken");
                if (rq_total >= 7) chk(!rq_valid, "no read request beyond the seventh");
`ifndef NC_NO_WHITEBOX
                chk(!(`WB_RD_READY_Q && `WB_S1_VALID_Q), "never ready while stage S1 is occupied");
`endif
            end
            prv_rq_v = rq_valid; prv_rq_r = rq_ready; prv_rq_addr = rq_addr; prv_rq_beats = rq_beats;
            prv_wq_v = wq_valid; prv_wq_r = wq_ready; prv_wq_addr = wq_addr; prv_wq_data = wq_data;
            prv_done_v = nc_done_valid; prv_done_r = nc_done_ready;
            if (nc_fault && !fault_seen_q) begin fault_seen_q = 1'b1; t_fault_seen = cyc; fcode_seen = nc_fault_code; end
            if (wq_valid && t_wq_first == 0) t_wq_first = cyc;
            if (nc_progress) begin
                prog_count = prog_count + 1;
                last_prog_cyc = cyc;
            end else if (nc_busy && !nc_done_valid && !nc_fault && (cyc - last_prog_cyc) > max_gap)
                max_gap = cyc - last_prog_cyc;

            if ((rq_valid && rq_ready) || (rd_valid && rd_ready) || (wq_valid && wq_ready) || wr_done)
                t_last_ddr = cyc;
            if (rd_valid && rd_ready && rd_error) t_err_taken = cyc;
            // ---- read request acceptance
            if (rq_valid && rq_ready) begin
                rq_total = rq_total + 1;
                rq_vcnt = 0;
                if (mon_en) begin
                    chk(rq_addr[4:0] == 5'd0, "rq address 32 B aligned");
                    chk(rq_beats == ((rq_total == 7) ? 8'd12 : 8'd16), "rq beats = 16 (12 for the last)");
                    chk(rq_addr >= cur_src && (rq_addr + 32 * rq_beats) <= (cur_src + 32'd3456), "rq inside the tensor");
                    chk(rq_addr == cur_src + 512 * (rq_total - 1), "rq address = src + 512 k");
                end
                lat = p_lat_min;
                if (p_lat_max > p_lat_min) begin
                    rs_rd = xr(rs_rd);
                    lat = p_lat_min + (rs_rd >> 8) % (p_lat_max - p_lat_min + 1);
                end
                q_addr[q_wp] = rq_addr; q_n[q_wp] = rq_beats; q_t[q_wp] = cyc + lat;
                q_wp = (q_wp + 1) % 64; q_cnt = q_cnt + 1;
                if (mon_en) chk(q_cnt <= 2, "at most two read requests outstanding");
            end else if (rq_valid) rq_vcnt = rq_vcnt + 1;
            else rq_vcnt = 0;
            rs_rd = xr(rs_rd);
            if (rq_block != 0) rq_ready <= 1'b0;
            else if (rq_dw1 >= 0) rq_ready <= (rq_vcnt >= ((rq_total == 1 && rq_dw2 >= 0) ? rq_dw2 : rq_dw1));
            else rq_ready <= (((rs_rd >> 8) % 100) < p_rq);

            // ---- read data
            if (rd_valid && rd_ready && stray_on) begin       // the executor consumed the stray beat
                stray_taken = 1'b1; stray_on = 1'b0;
                rd_valid <= 1'b0; rd_last <= 1'b0;
            end else if (rd_valid && rd_ready) begin
                rd_beats = rd_beats + 1;
                bcur = bcur + 1;
                if (bcur == q_n[q_rp]) begin bcur = 0; q_rp = (q_rp + 1) % 64; q_cnt = q_cnt - 1; end
                rs_rd = xr(rs_rd);
                gap_left = (((rs_rd >> 8) % 100) < p_gap) ? 1 + ((rs_rd >> 20) % 3) : 0;
                if (gap_fixed > 0 && rd_beats <= gap_first_n) gap_left = gap_fixed;
                rd_valid <= 1'b0; rd_error <= 1'b0; rd_last <= 1'b0;
            end
            if (stray_pend && !stray_on && !rd_valid && q_cnt == 0) begin   // a beat nobody asked for
                rd_valid <= 1'b1; rd_data <= {8{32'h5A5A_5A5A}}; rd_last <= 1'b0; rd_error <= 1'b0;
                stray_on = 1'b1; stray_pend = 1'b0; t_stray = cyc + 1;
            end else if (!stray_on && (!rd_valid || rd_ready) && q_cnt > 0 && cyc >= q_t[q_rp] && gap_left == 0 &&
                !(inj_stall_at >= 0 && beats_given >= inj_stall_at)) begin
                rd_valid <= 1'b1;
                rd_data  <= mem[((q_addr[q_rp] - HEAP) >> 5) + bcur];
                rd_last  <= (bcur == q_n[q_rp] - 1) ^ (beats_given == inj_last_at);
                rd_error <= (beats_given == inj_err_at);
                beats_given = beats_given + 1;
            end else if (gap_left > 0) gap_left = gap_left - 1;

            // ---- write acceptance
            if (wq_valid && wq_ready) begin
                wq_vcnt = 0;
                if (mon_en) begin
                    chk(wr_total < 3, "at most three write beats");
                    chk(wq_addr == cur_dst + 32 * wr_total, "write address order");
                    chk(wq_mask == 32'hFFFF_FFFF, "write byte enable all ones");
                    chk(wq_last == 1'b1, "write beat is a 1-beat request");
                end
                if (wq_addr >= HEAP && ((wq_addr - HEAP) >> 5) < MEMB) begin
                    for (k = 0; k < 32; k = k + 1)
                        if (wq_mask[k]) mem[(wq_addr - HEAP) >> 5][8*k +: 8] = wq_data[8*k +: 8];
                end else begin
                    chk(1'b0, "write address inside the window");
                end
                lat = p_ack_min;
                if (p_ack_max > p_ack_min) begin
                    rs_wr = xr(rs_wr);
                    lat = p_ack_min + (rs_wr >> 8) % (p_ack_max - p_ack_min + 1);
                end
                last_ack_t = (cyc + lat > last_ack_t + ack_space) ? cyc + lat : last_ack_t + ack_space;
                if (wq_last) begin
                    a_t[a_wp] = last_ack_t; a_e[a_wp] = (wr_total == inj_wrerr_at); a_i[a_wp] = wr_total;
                    a_wp = (a_wp + 1) % 64; a_cnt = a_cnt + 1;
                end
                wr_total = wr_total + 1;
                chk(a_cnt <= WRCAP, "outstanding writes within MAX_WR_OUT (effective 1..3)");
            end else if (wq_valid) wq_vcnt = wq_vcnt + 1;
            else wq_vcnt = 0;
            rs_wr = xr(rs_wr);
            if (wq_block != 0) wq_ready <= 1'b0;
            else if (wq_dw >= 0) wq_ready <= (wq_vcnt >= wq_dw);
            else wq_ready <= (((rs_wr >> 8) % 100) < p_wq);
            wr_done <= 1'b0; wr_err <= 1'b0;
            if (inj_stray) begin wr_done <= 1'b1; inj_stray = 1'b0; end
            if (inj_stray_err) begin wr_err <= 1'b1; inj_stray_err = 1'b0; end
            if (late_err_q) begin wr_err <= 1'b1; t_err_taken = cyc; late_err_q = 1'b0; end
            if (a_cnt > 0 && cyc >= a_t[a_rp] && !(inj_noack_at >= 0 && a_i[a_rp] >= inj_noack_at)) begin
                wr_done <= 1'b1;
                if (inj_late_err && a_e[a_rp]) late_err_q = 1'b1;       // error one cycle after the done pulse
                else wr_err <= a_e[a_rp];
                if (a_e[a_rp] && !inj_late_err) t_err_taken = cyc;
                a_rp = (a_rp + 1) % 64; a_cnt = a_cnt - 1; wr_acks = wr_acks + 1;
            end
        end
    end

    // ------------------------------------------------------------ helpers
    task wait_cycles(input integer n);
        integer i;
        begin for (i = 0; i < n; i = i + 1) @(posedge clk); #1; end
    endtask

    task arm_models;                        // fresh per-run counters, no injection
        begin
            @(negedge clk);
            q_wp = 0; q_rp = 0; q_cnt = 0; bcur = 0; gap_left = 0; beats_given = 0;
            rq_total = 0; rd_beats = 0; a_wp = 0; a_rp = 0; a_cnt = 0; last_ack_t = 0;
            wr_total = 0; wr_acks = 0; max_gap = 0; prog_count = 0; last_prog_cyc = cyc;
            fault_seen_q = 1'b0; t_fault_seen = 0; t_err_taken = 0; t_last_ddr = cyc;
            t_wq_first = 0; rq_vcnt = 0; wq_vcnt = 0;
            stray_pend = 1'b0; stray_on = 1'b0; stray_taken = 1'b0;
        end
    endtask

    task set_profile(input integer prq, input integer lmin, input integer lmax, input integer gap,
                     input integer pwq, input integer amin, input integer amax);
        begin
            p_rq = prq; p_lat_min = lmin; p_lat_max = lmax; p_gap = gap;
            p_wq = pwq; p_ack_min = amin; p_ack_max = amax;
        end
    endtask

    task no_injection;
        begin
            inj_err_at = -1; inj_last_at = -1; inj_stall_at = -1; inj_wrerr_at = -1;
            inj_noack_at = -1; rq_block = 0; wq_block = 0; inj_late_err = 1'b0; late_err_q = 1'b0;
            rq_dw1 = -1; rq_dw2 = -1; wq_dw = -1; ack_space = 1; gap_fixed = 0; gap_first_n = 0;
        end
    endtask

    task set_good_fields;
        begin
            nc_op = 4'd3; nc_profile = 4'd5; nc_c = 8'd96; nc_cin = 8'd96;
            nc_h = 10'd1; nc_w = 10'd1; nc_in_h = 10'd6; nc_in_w = 10'd6;
            nc_src = cur_src; nc_dst = cur_dst; nc_node = 8'd58;
        end
    endtask

    task scramble_fields;                    // the hand-off need not stay stable after the pulse
        begin
            rs_misc = xr(rs_misc); nc_op = rs_misc[3:0]; nc_profile = rs_misc[7:4];
            rs_misc = xr(rs_misc); nc_c = rs_misc[7:0]; nc_cin = rs_misc[15:8];
            rs_misc = xr(rs_misc); nc_src = rs_misc; nc_dst = ~rs_misc;
            nc_h = rs_misc[9:0]; nc_w = rs_misc[19:10]; nc_in_h = rs_misc[29:20];
            nc_in_w = ~nc_h; nc_node = nc_h[7:0];
        end
    endtask

    task pulse_start;
        begin
            @(negedge clk); nc_start = 1'b1;
            @(negedge clk); nc_start = 1'b0;
            scramble_fields;
        end
    endtask

    integer run_res, run_cycles, t_start;
    // run_res: 0 = nc_done_valid seen, 1 = nc_fault seen, 2 = timeout
    task wait_done_or_fault(input integer maxcyc);
        integer n;
        begin
            n = 0; run_res = 2;
            while (n < maxcyc && run_res == 2) begin
                @(posedge clk); #1;
                n = n + 1;
                if (nc_fault) run_res = 1;
                else if (nc_done_valid) run_res = 0;
            end
            run_cycles = cyc - t_start;
        end
    endtask

    // the fault flag is recorded by the model one edge after wait_done_or_fault returns: settle first,
    // then require a recorded fault time within `hi` cycles after the event edge t_ev
    task chk_lat(input integer t_ev, input integer hi, input [8*80-1:0] tag);
        begin
            wait_cycles(2);
            chk(t_fault_seen != 0 && t_fault_seen >= t_ev && (t_fault_seen - t_ev) <= hi, tag);
        end
    endtask

    task chk_idle(input [8*80-1:0] tag);     // every output of an idle block is low
        begin
            chk(!nc_busy && !nc_fault && !nc_done_valid && !rq_valid && !wq_valid && !rd_ready && nc_fault_code == 8'd0, tag);
        end
    endtask

    task pop_done(input integer hold);        // hold done_ready low for `hold` cycles first
        integer i;
        begin
            for (i = 0; i < hold; i = i + 1) begin
                @(posedge clk); #1;
                chk(nc_done_valid && nc_busy && !nc_fault, "done stays valid while not popped");
                chk(!rq_valid && !wq_valid && !rd_ready, "no traffic while done pending");
            end
            @(negedge clk); nc_done_ready = 1'b1;
            @(posedge clk); #1;
            @(negedge clk); nc_done_ready = 1'b0;
            wait_cycles(1);
            chk_idle("idle after pop: all outputs low");
        end
    endtask

    task do_reset(input integer n);          // dp reset with the memory-side abort
        begin
            @(negedge clk); abort_mem = 1'b1; rst_n = 1'b0;
            repeat (n) @(negedge clk);
            rst_n = 1'b1;
            @(negedge clk); abort_mem = 1'b0;
            wait_cycles(2);
        end
    endtask

    reg case_loaded = 1'b0;
    integer cur_ix;                          // vector case in use (the index is taken modulo ncases)
    task load_case(input integer idx);       // memory image + reference for case idx
        integer i, ix;
        reg [31:0] gx, gy;
        reg [8*220-1:0] fn;
        begin
            ix = idx % ncases; cur_ix = ix;
            for (i = 0; i < 108; i = i + 1) tin[i] = {256{1'bx}};      // a missing/short file stays X
            for (i = 0; i < 3; i = i + 1) texp[i] = {256{1'bx}};
            $sformat(fn, "%0s/nc_c%0d_in.hex", vecdir, ix);  $readmemh(fn, tin);
            $sformat(fn, "%0s/nc_c%0d_exp.hex", vecdir, ix); $readmemh(fn, texp);
            chk(^tin[0] !== 1'bx && ^tin[107] !== 1'bx && ^texp[0] !== 1'bx && ^texp[2] !== 1'bx, "vector files read");
            for (i = 0; i < MEMB; i = i + 1) begin      // garbage everywhere (stray access detector)
                rs_mem = xr(rs_mem); gx = rs_mem;
                rs_mem = xr(rs_mem); gy = rs_mem;
                mem[i] = {gx, gy, gx ^ gy, ~gx, ~gy, gx + gy, gx - gy, gx ^ i};
            end
            cur_src = HEAP + 4096 * cs_src[ix];
            cur_dst = HEAP + 4096 * cs_dst[ix];
            for (i = 0; i < 3; i = i + 1) sv_dst[i] = mem[128 * cs_dst[ix] + i];
            for (i = 0; i < 108; i = i + 1) mem[128 * cs_src[ix] + i] = tin[i];
            for (i = 0; i < MEMB; i = i + 1) refm[i] = mem[i];
            for (i = 0; i < 3; i = i + 1) refm[128 * cs_dst[ix] + i] = texp[i];
            case_loaded = 1'b1;
        end
    endtask

    task restore_case;                       // fast: the input tensor and the destination beats as loaded
        integer i;
        begin
            for (i = 0; i < 108; i = i + 1) mem[128 * cs_src[cur_ix] + i] = tin[i];
            for (i = 0; i < 3; i = i + 1) mem[128 * cs_dst[cur_ix] + i] = sv_dst[i];
        end
    endtask

    task use_case(input integer idx);        // load once, then restore
        begin
            if (!case_loaded || (idx % ncases) != cur_ix) load_case(idx);
            else restore_case;
        end
    endtask

    task compare_mem(input [8*40-1:0] tag);
        integer i, bad;
        begin
            bad = 0;
            for (i = 0; i < MEMB; i = i + 1)
                if (mem[i] !== refm[i]) begin
                    bad = bad + 1;
                    if (bad <= 3) $display("MISMATCH %0s beat %0d got %h exp %h", tag, i, mem[i], refm[i]);
                end
            chk(bad == 0, tag);
        end
    endtask

    task chk_result(input [8*40-1:0] tag);   // the 96 result bytes only (fast)
        integer i, byte_bad;
        begin
            byte_bad = 0;
            for (i = 0; i < 96; i = i + 1)
                if (mem[128 * cs_dst[cur_ix] + i / 32][8 * (i % 32) +: 8] !== texp[i / 32][8 * (i % 32) +: 8])
                    byte_bad = byte_bad + 1;
            checks = checks + 1;
            if (byte_bad != 0) begin
                errors = errors + 1;
                $display("FAIL: %0s: %0d output bytes differ", tag, byte_bad);
                if (failfast) begin
                    $display("TB_P10_NONCONV_EXEC: FAIL checks=%0d errors=%0d", checks, errors);
                    $fatal(1, "failfast");
                end
            end
        end
    endtask

    // full positive run of case idx under the current profile
    task run_case(input integer idx, input integer hold);
        integer i, byte_bad, pc0;
        begin
            use_case(idx);
            arm_models;
            set_good_fields;
            mon_en = 1'b1;
            pulse_start;
            t_start = cyc;    // falling edge immediately after the START sampling edge
            wait_done_or_fault(40000);
            chk(run_res == 0, "node completes without fault");
            if (run_res == 0) begin
                chk(rd_beats == 108, "108 read beats");
                chk(rq_total == 7, "7 read requests");
                chk(wr_total == 3 && wr_acks == 3, "3 writes, 3 acks before done");
                chk(prog_count >= 300, "progress pulses for the real work");
                chk(max_gap < 300, "max progress gap bounded");
                pop_done(hold);
                wait_cycles(3);
                pc0 = prog_count;
                wait_cycles(20);
                chk(prog_count == pc0, "no progress pulses while idle");
                byte_bad = 0;
                for (i = 0; i < 96; i = i + 1)
                    if (mem[128 * cs_dst[cur_ix] + i / 32][8 * (i % 32) +: 8] !== texp[i / 32][8 * (i % 32) +: 8])
                        byte_bad = byte_bad + 1;
                checks = checks + 96;
                if (byte_bad != 0) begin errors = errors + byte_bad; $display("FAIL: %0d output bytes differ", byte_bad); end
                compare_mem("memory == reference image");
            end
            mon_en = 1'b0;
            wait_cycles(4);
            chk(!nc_fault, "no fault after positive run");
        end
    endtask

    // ------------------------------------------------------------ negative-test helpers
    integer t_pulse;
    task pulse_start_t;                      // pulse_start that records the sampling edge
        begin
            @(negedge clk); nc_start = 1'b1; t_pulse = cyc + 1;
            @(negedge clk); nc_start = 1'b0;
            scramble_fields;
        end
    endtask

    // after a start (or while running): the node must fault with `code`, sticky, never done
    task expect_fault(input [7:0] code, input integer maxcyc, input [8*80-1:0] tag);
        integer i;
        begin
            wait_done_or_fault(maxcyc);
            chk(run_res == 1, tag);
            chk(nc_fault_code == code, tag);
            for (i = 0; i < 12; i = i + 1) begin
                wait_cycles(1);
                chk(nc_fault && nc_busy && !nc_done_valid && nc_fault_code == code, "fault sticky, busy, never done");
            end
            chk(!rq_valid && !wq_valid && !rd_ready, "no new DDR activity after a fault");
        end
    endtask

    task recover_light;                      // dp reset + idle check (sweeps)
        begin
            do_reset(2);
            chk_idle("idle and clean after dp reset");
        end
    endtask

    task recover_and_run(input integer idx);   // dp reset, then a full bit-exact run
        begin
            do_reset(3);
            chk_idle("idle and clean after dp reset");
            no_injection; inj_stray = 1'b0; inj_stray_err = 1'b0;
            set_profile(100, 0, 3, 0, 100, 1, 3);
            run_case(idx, 0);
        end
    endtask

    task bad_start(input [3:0] op, input [3:0] prof, input [7:0] c, input [7:0] cin, input [9:0] h,
                   input [9:0] w, input [9:0] ih, input [9:0] iw, input [31:0] src, input [31:0] dst,
                   input [8*40-1:0] tag);
        begin
            arm_models; no_injection; mon_en = 1'b0;
            nc_op = op; nc_profile = prof; nc_c = c; nc_cin = cin; nc_h = h; nc_w = w;
            nc_in_h = ih; nc_in_w = iw; nc_src = src; nc_dst = dst;
            t_start = cyc + 1;
            pulse_start_t;
            wait_done_or_fault(40);
            chk(run_res == 1, tag);
            chk_lat(t_pulse, 3, tag);
            chk(nc_fault_code == 8'h02, tag);
            wait_cycles(30);
            chk(rq_total == 0 && wr_total == 0 && !rq_valid && !wq_valid && !nc_done_valid && nc_fault && nc_busy,
                "refused start: no DDR traffic, no done");
            do_reset(2);
        end
    endtask

    // ------------------------------------------------------------ fault-injection tasks
    task prep_run(input integer idx);
        begin
            use_case(idx); arm_models; no_injection; set_good_fields; mon_en = 1'b0;
            set_profile(100, 2, 4, 0, 100, 1, 3);
        end
    endtask

    task t_rderr(input integer bi, input integer full);
        begin
            prep_run(10); inj_err_at = bi;
            set_profile(100, 2 + (bi % 5), 2 + (bi % 5), (bi % 3) * 30, 100, 1, 3);
            t_start = cyc + 1; pulse_start;
            expect_fault(8'h07, 40000, "rd_error -> fault 0x07");
            chk_lat(t_err_taken, 3, "fault within 3 cycles of the error beat");
            chk(rd_beats == bi + 1, "no beat accepted after the error beat");
            chk(wr_total == 0, "no write after a read error");
            if (full != 0) recover_and_run(11); else recover_light;
        end
    endtask

    task t_lastbad(input integer bi, input integer full);
        begin
            prep_run(10); inj_last_at = bi;
            t_start = cyc + 1; pulse_start;
            expect_fault(8'h0B, 40000, "wrong rd_last position -> 0x0B");
            if (full != 0) recover_and_run(12); else recover_light;
        end
    endtask

    task t_neg(input integer byteidx);
        begin
            prep_run(10);
            mem[((cur_src - HEAP) >> 5) + byteidx / 32][8 * (byteidx % 32) +: 8] = 8'h9C;
            t_start = cyc + 1; pulse_start;
            expect_fault(8'h09, 40000, "negative S8 sample -> fault 0x09");
            chk(wr_total == 0, "no write after a numeric fault");
            recover_and_run(13);
        end
    endtask

    task t_wrerr(input integer wi, input integer lat, input integer full);
        begin
            prep_run(10); inj_wrerr_at = wi;
            wq_dw = lat % 4;
            set_profile(100, 2, 4, 0, 100, lat, lat);
            t_start = cyc + 1; pulse_start;
            expect_fault(8'h07, 40000, "wr_err -> fault 0x07");
            chk_lat(t_err_taken, 3, "fault within 3 cycles of the write error");
            if (full != 0) recover_and_run(14); else recover_light;
        end
    endtask

    task t_wrerr_late;                       // error flag one cycle after the last ack
        begin
            prep_run(10); inj_wrerr_at = 2; inj_late_err = 1'b1;
            t_start = cyc + 1; pulse_start;
            expect_fault(8'h07, 40000, "late wr_err after the last ack -> 0x07");
            chk(wr_acks == 3, "all three writes were acked before the late error");
            recover_and_run(14);
        end
    endtask

    task t_midreset(input integer off, input integer len, input integer idx);
        begin
            prep_run(idx);
            set_profile(100, 12, 16, 0, 100, 12, 12);
            t_start = cyc + 1; pulse_start;
            wait_cycles(off);
            do_reset(len);
            chk_idle("clean after mid-flight reset");
            wait_cycles(40);
            chk_idle("stays idle after mid-flight reset");
            set_profile(60, 0, 24, 30, 50, 1, 20);
            run_case((idx % 4) + 13, 0);
        end
    endtask

    // a complete job under the current deterministic knobs; no fault allowed; returns with the completion popped
    task chained_job(input integer idx, input integer maxcyc, input [8*80-1:0] tag);
        begin
            use_case(idx); arm_models; set_good_fields; mon_en = 1'b1;
            t_start = cyc + 1; pulse_start;
            wait_done_or_fault(maxcyc);
            chk(run_res == 0, tag);
            if (run_res == 0) begin
                chk(rd_beats == 108 && rq_total == 7 && wr_total == 3 && wr_acks == 3, "beat counts 108 / 7 requests / 3 / 3");
                pop_done(0);
                chk_result("result of the chained-wait job");
            end else begin
                mon_en = 1'b0;
                do_reset(3);
            end
            mon_en = 1'b0;
            no_injection;
        end
    endtask

    // stray read beat: mode 0 = before the first request is accepted, 1 = between two requests,
    // 2 = after the last beat (rd_ready is low: not consumed, the job completes)
    task stray_test(input integer mode, input [8*80-1:0] tag);
        integer n;
        begin
            use_case(10); arm_models; no_injection; set_good_fields; mon_en = 1'b0;
            set_profile(100, 2, 2, 0, 100, 1, 1);
            if (mode == 0) rq_dw1 = 60;
            else if (mode == 1) begin rq_dw1 = 0; rq_dw2 = 80; end
            t_start = cyc + 1; pulse_start_t;
            if (mode == 0) wait_cycles(4);
            else if (mode == 1) begin
                n = 0;
                while (!(rd_beats >= 16 && q_cnt == 0) && n < 4000) begin wait_cycles(1); n = n + 1; end
                chk(n < 4000, "first request completely received");
                wait_cycles(6);
            end else begin
                n = 0;
                while (!(rd_beats >= 108) && n < 4000) begin wait_cycles(1); n = n + 1; end
                chk(n < 4000, "all 108 beats received");
            end
            stray_pend = 1'b1;
            if (mode < 2) begin
                wait_done_or_fault(300);
                chk(run_res == 1 && nc_fault_code == 8'h0B, tag);
                chk(stray_taken, "the stray beat was consumed by the executor");
                chk_lat(t_stray, 3, "fault within 3 cycles of the stray beat");
                chk(wr_total == 0, "no write after the stray beat");
                chk(rq_total == mode, "no request accepted after the stray beat");
                recover_light;
            end else begin
                wait_done_or_fault(3000);
                chk(run_res == 0, "stray beat after the last beat does not disturb the job");
                chk(!stray_taken, "rd_ready low: the late stray beat is not consumed");
                if (run_res == 0) begin
                    pop_done(0);
                    chk_result("result with a late stray beat");
                end
                do_reset(2);
                chk_idle("idle after the late stray beat");
            end
            no_injection;
        end
    endtask

    // ------------------------------------------------------------ sweeps
    integer nz_pos;
    task neg_one(input integer p, input integer val);     // one negative byte at tensor position p
        begin
            restore_case;
            mem[128 * cs_src[cur_ix] + p / 32][8 * (p % 32) +: 8] = val[7:0];
            arm_models; set_good_fields;
            t_start = cyc + 1; pulse_start;
            wait_done_or_fault(2 * 108 + 120);
            chk(run_res == 1 && nc_fault_code == 8'h09, "negative byte -> fault 0x09");
            chk(wr_total == 0, "no write after a numeric fault");
            // beat b is taken at 2b+5 cycles while the group pipeline keeps up, later it follows the emission
            // rate (38 cycles per 13.5 beats): 3b+20 holds everywhere and rules out a detection at job end
            chk_lat(t_start, 3 * (p / 32) + 20, "negative byte detected when its beat is taken");
            do_reset(1);
            chk_idle("idle after the negative-byte reset");
        end
    endtask

    task t_neg_sweep;
        integer b, l, v;
        begin
            use_case(10); no_injection; mon_en = 1'b0;
            set_profile(100, 0, 0, 0, 100, 1, 1);
            v = 0;
            if (long_run) begin
                for (b = 0; b < 3456; b = b + 1) begin
                    neg_one(b, 8'h80 + (v % 128)); v = v + 7;
                end
            end else begin
                for (b = 0; b < 108; b = b + 1) begin          // every beat with two lanes
                    neg_one(b * 32 + (b % 32), 8'h80 + (v % 128)); v = v + 7;
                    neg_one(b * 32 + (31 - (b % 32)), 8'hFF - (v % 128)); v = v + 5;
                end
                for (l = 0; l < 32; l = l + 1) begin           // every lane at the first, a middle and the last beat
                    neg_one(0 * 32 + l, 8'h80 + l);
                    neg_one(53 * 32 + l, 8'hFF - l);
                    neg_one(107 * 32 + l, 8'h80 + 3 * l);
                end
            end
            neg_one(3455, 8'h80);                                // exact boundary value
            neg_one(0, 8'hFF);
        end
    endtask

    // 1-cycle dp reset at offset `off` of a job, new job started in the first cycle after the reset
    task t_reset_restart(input integer off);
        integer i, byte_bad;
        begin
            prep_run(10 + (off % 3));
            set_profile(100, 3, 3, 0, 100, 2, 2);
            t_start = cyc + 1; pulse_start;
            wait_cycles(off);
            @(negedge clk); abort_mem = 1'b1; rst_n = 1'b0;
            @(negedge clk); rst_n = 1'b1; abort_mem = 1'b0;          // the first cycle after the reset: restart
            set_good_fields; nc_start = 1'b1; mon_en = 1'b1;
            t_start = cyc + 1;
            @(negedge clk); nc_start = 1'b0; scramble_fields;
            wait_done_or_fault(1500);
            chk(run_res == 0, "restart right after a 1-cycle dp reset completes");
            if (run_res == 0) begin
                chk(rd_beats == 108 && wr_total == 3 && wr_acks == 3, "restart: 108 beats, 3 writes, 3 acks");
                pop_done(0);
                chk_result("result after reset + restart");
            end else begin
                mon_en = 1'b0;
                do_reset(3);
            end
            mon_en = 1'b0;
        end
    endtask

    // X on the hand-off fields: the unused ones always, the used ones after the start cycle
    task t_xfields;
        begin
            use_case(10); arm_models; no_injection; set_good_fields; mon_en = 1'b1;
            set_profile(100, 2, 4, 0, 100, 1, 3);
            nc_flags = 8'hxx; nc_srcb = 32'hx; nc_pw0 = 32'hx; nc_pw1 = 32'hx; nc_pw2 = 32'hx; nc_pw3 = 32'hx;
            nc_model = 2'bx; nc_fid = 16'hx; nc_fcfg = {840{1'bx}};
            t_start = cyc + 1;
            @(negedge clk); nc_start = 1'b1;
            @(negedge clk); nc_start = 1'b0;
            nc_node = 8'hx; nc_op = 4'hx; nc_profile = 4'hx; nc_c = 8'hx; nc_h = 10'hx; nc_w = 10'hx;
            nc_cin = 8'hx; nc_in_h = 10'hx; nc_in_w = 10'hx; nc_src = 32'hx; nc_dst = 32'hx;
            wait_done_or_fault(40000);
            chk(run_res == 0, "job with X on the hand-off fields after the start cycle completes");
            if (run_res == 0) begin
                pop_done(0);
                chk_result("result with X hand-off fields");
            end else do_reset(3);
            mon_en = 1'b0;
            nc_flags = 8'h02; nc_srcb = 32'd0; nc_pw0 = 32'd0; nc_pw1 = 32'd0; nc_pw2 = 32'd0; nc_pw3 = 32'd0;
            nc_model = 2'd1; nc_fid = 16'd0; nc_fcfg = 840'd0;
            set_good_fields;
        end
    endtask

`ifndef NC_NO_WHITEBOX
    // ---- N11: the defensive frontend checks cannot be reached through the ports (the emitter feeds legal
    // samples), so each one is exercised by forcing the corresponding frontend net for one cycle.
    reg [31:0] inj_t32;
    reg [2:0]  inj_g3;
    task inj_fe_flag(input integer which, input integer delay, input [7:0] code, input [8*80-1:0] tag);
        begin                                // which 0: frontend fault, 1: frontend done while busy
            prep_run(10); set_profile(100, 2, 4, 0, 100, 1, 2);
            t_start = cyc + 1; pulse_start;
            wait_cycles(delay);
            @(negedge clk);
            if (which == 0) force `WB_FE_FAULT = 1'b1;
            else begin force `WB_FE_DONE = 1'b1; force `WB_FE_BUSY = 1'b1; end
            @(negedge clk);
            if (which == 0) release `WB_FE_FAULT;
            else begin release `WB_FE_DONE; release `WB_FE_BUSY; end
            expect_fault(code, 12, tag);
            chk(wr_total == 0, "no write after the injected frontend fault");
            recover_light;
        end
    endtask

    task inj_result(input integer field, input integer nth, input [8*80-1:0] tag);
        integer n, seen;                     // field 0 group, 1 mask, 2 tag, 3 error flag, 4 ninth result
        reg hit;
        begin
            prep_run(10); set_profile(100, 2, 4, 0, 100, 1, 2);
            t_start = cyc + 1; pulse_start;
            hit = 1'b0; seen = 0; n = 0;
            while (!hit && n < 30000) begin
                @(negedge clk); n = n + 1;
                if (field != 4) begin
                    if (`WB_FE_VALID === 1'b1 && `WB_ST_Q == WB_ST_RUN) begin
                        if (seen == nth) begin
                            hit = 1'b1;
                            case (field)
                                0: begin inj_g3 = `WB_FE_GROUP ^ 3'd1; force `WB_FE_GROUP = inj_g3; end
                                1: force `WB_FE_MASK = 12'hFFE;
                                2: begin inj_t32 = `WB_FE_TAG ^ 32'h0000_0100; force `WB_FE_TAG = inj_t32; end
                                default: force `WB_FE_ERROR = 12'h001;
                            endcase
                        end
                        seen = seen + 1;
                    end
                end else begin
                    if (`WB_OUT_CNT_Q == 4'd8 && `WB_ST_Q == WB_ST_RUN) begin
                        hit = 1'b1;
                        inj_t32 = `WB_EXP_TAG;
                        force `WB_FE_VALID = 1'b1; force `WB_FE_GROUP = 3'd0; force `WB_FE_MASK = 12'hFFF;
                        force `WB_FE_TAG = inj_t32; force `WB_FE_ERROR = 12'd0;
                    end
                end
            end
            chk(hit, "frontend injection point reached");
            @(negedge clk);
            release `WB_FE_VALID; release `WB_FE_GROUP; release `WB_FE_MASK; release `WB_FE_TAG; release `WB_FE_ERROR;
            expect_fault(field == 3 ? 8'h09 : 8'h0B, 12, tag);
            recover_light;
        end
    endtask
`endif

    // ------------------------------------------------------------ main sequence
    integer fd, ni, ci, sp, dp, rc, i, j, g, off, run0_cycles, run16_cycles, wl;
    reg [8*24-1:0] nm;
    reg [8*220-1:0] mname;
    integer reset_offs [0:11];
    integer sec_c0, sec_e0;
    task section(input [8*60-1:0] name);
        begin
            $display("INFO: section %0s done: checks=%0d errors=%0d (cycle %0d)", name, checks - sec_c0, errors - sec_e0, cyc);
            sec_c0 = checks; sec_e0 = errors;
        end
    endtask

    initial begin : main
        rs_misc = 32'h0BAD_5EED;
        lite = $test$plusargs("SHORT");
        long_run = $test$plusargs("LONG") || $test$plusargs("NEGALL");
        failfast = $test$plusargs("FAILFAST");
        sec_c0 = 0; sec_e0 = 0;
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_NONCONV_EXEC: FAIL missing +VECDIR");
            $fatal(1, "missing +VECDIR");
        end
        $sformat(mname, "%0s/nc_manifest.txt", vecdir);
        fd = $fopen(mname, "r");
        if (fd == 0) begin
            $display("TB_P10_NONCONV_EXEC: FAIL cannot open %0s", mname);
            $fatal(1, "missing manifest");
        end
        rc = $fscanf(fd, "%d\n", ncases);
        if (rc != 1 || ncases < 1 || ncases > MAXC) begin
            $display("TB_P10_NONCONV_EXEC: FAIL bad manifest");
            $fatal(1, "bad manifest");
        end
        for (ni = 0; ni < ncases; ni = ni + 1) begin
            rc = $fscanf(fd, "%d %d %d %s\n", ci, sp, dp, nm);
            chk(rc == 4 && ci == ni, "manifest line");
            cs_src[ni] = sp; cs_dst[ni] = dp; cs_name[ni] = nm;
        end
        $fclose(fd);
        $display("INFO: DMA_TIMEOUT=%0d MAX_WR_OUT=%0d (effective %0d) short=%0d long=%0d failfast=%0d", TMO, WRMAX, WRCAP,
                 lite, long_run, failfast);
        reset_offs[0] = 2;   reset_offs[1] = 6;   reset_offs[2] = 15;  reset_offs[3] = 33;
        reset_offs[4] = 61;  reset_offs[5] = 100; reset_offs[6] = 160; reset_offs[7] = 230;
        reset_offs[8] = 300; reset_offs[9] = 380; reset_offs[10] = 470; reset_offs[11] = 900;
        abort_mem = 1'b0; rst_n = 1'b0;
        q_wp = 0; q_rp = 0; q_cnt = 0; bcur = 0; gap_left = 0; a_wp = 0; a_rp = 0; a_cnt = 0;
        last_ack_t = 0; beats_given = 0; rq_total = 0; rd_beats = 0; wr_total = 0; wr_acks = 0;
        prog_count = 0; max_gap = 0; last_prog_cyc = 0; fault_seen_q = 1'b0; t_last_ddr = 0;
        t_wq_first = 0; rq_vcnt = 0; wq_vcnt = 0; fcode_seen = 8'd0;
        prv_rq_v = 0; prv_wq_v = 0; prv_done_v = 0; prv_rq_r = 0; prv_wq_r = 0; prv_done_r = 0;
        repeat (6) @(negedge clk);
        rst_n = 1'b1;
        wait_cycles(3);
        gmon_en = 1'b1;
        chk_idle("idle after reset");

        if (TMO_E < 4) begin
            // ---- tiny time-out (DMA_TIMEOUT 0..3): only elaboration, a request that is never accepted and the reset
            use_case(10); arm_models; no_injection; set_good_fields; mon_en = 1'b0;
            rq_block = 1; t_start = cyc + 1; pulse_start_t;
            expect_fault(8'h07, 200, "tiny time-out: request never accepted -> 0x07");
            chk_lat(t_pulse, TMO_E + 4, "tiny time-out fires within TMO_E + 4 cycles");
            recover_light;
            section("TINY");
        end else begin

        // ---- T1: every vector case, ideal memory
        no_injection;
        set_profile(100, 0, 0, 0, 100, 1, 1);
        for (ni = 0; ni < ncases; ni = ni + 1) begin
            if (!(lite && ni > 2)) begin
                run_case(ni, 0);
                if (ni == 0) run0_cycles = run_cycles;
                chk(run_cycles <= CYC_IDEAL_MAX, "ideal-memory start->done within the design bound");
            end
        end
        $display("INFO: cycles start->done_valid, ideal memory (0-cycle latency, 1-cycle ack): %0d", run0_cycles);
        section("T1");
        // ---- T2: DDR latency model of the contract (16 UI cycles ~ 12 engine cycles, ack 12)
        set_profile(100, 12, 16, 0, 100, 12, 12);
        run_case(0, 0);
        run16_cycles = run_cycles;
        $display("INFO: cycles start->done_valid, latency 12..16, ack 12: %0d", run16_cycles);
        chk(run16_cycles <= CYC_CONTRACT, "S6 memory: start->done within the contract estimate 404");
        chk(run16_cycles <= CYC_S6_MAX, "S6 memory: start->done within the design bound");
        run_case(2, 0);
        chk(run_cycles <= CYC_CONTRACT, "S6 memory (case 2): within the contract estimate 404");
        chk(run_cycles <= CYC_S6_MAX, "S6 memory (case 2): within the design bound");
        // slow write acknowledges: with MAX_WR_OUT >= 3 all writes are in flight, with a smaller one they
        // are serialised (the model checks the outstanding count), the result is the same
        set_profile(100, 0, 0, 0, 100, 20, 20);
        run_case(2, 0);
        set_profile(100, 1, 3, 0, 100, 3, 40);
        run_case(5, 0);
        section("T2");
        if (!lite) begin
            // ---- T3: random memory profiles (request ready, latency, bubbles, write ready, ack delay)
            for (ni = 0; ni < ncases; ni = ni + 1) begin
                case (ni % 3)
                    0: set_profile(60, 0, 24, 30, 50, 1, 20);
                    1: set_profile(20, 10, 60, 60, 10, 5, 80);
                    default: set_profile(100, 0, 3, 5, 100, 1, 3);
                endcase
                run_case(ni, (ni % 4 == 3) ? 7 : 0);
            end
            section("T3");
            // ---- T4: back-to-back repeats without reset, done held low for a long time
            set_profile(70, 0, 8, 20, 70, 1, 6);
            run_case(0, 300);
            run_case(0, 0);
            run_case(2, 0);
            section("T4");
        end
        // ---- T5: request channel stalled for TMO/2 cycles (below DMA_TIMEOUT): no fault, then completes
        use_case(2); arm_models; no_injection; set_good_fields; mon_en = 1'b1;
        set_profile(100, 0, 2, 0, 100, 1, 2);
        rq_block = 1; t_start = cyc + 1; pulse_start;
        wait_cycles(W_HALF);
        chk(!nc_fault && nc_busy && rq_valid && rq_total == 0, "request stall tolerated below DMA_TIMEOUT");
        rq_block = 0;
        wait_done_or_fault(40000);
        chk(run_res == 0, "completes after the request stall");
        pop_done(0);
        compare_mem("memory == reference after request stall");
        mon_en = 1'b0;
        section("T5");

        // ---- T6: chained waits: every progress event clears the no-progress timer
        // A: acknowledges spaced W_B apart (each wait below the limit, the sum above it)
        no_injection; set_profile(100, 0, 0, 0, 100, W_B, W_B); ack_space = W_B;
        chained_job(10, 20 * TMO + 40000, "spaced acks must not time out");
        // B: request accept W_A + first beat W_A later, for every request
        no_injection; set_profile(100, W_A, W_A, 0, 100, 1, 1); rq_dw1 = W_A;
        chained_job(11, 40 * TMO + 40000, "accept + first-beat waits must not time out");
        // C: request 1 stays unaccepted for 2*TMO cycles while the beats of request 0 trickle in
        no_injection; set_profile(100, 2, 2, 0, 100, 1, 1); rq_dw1 = 0; rq_dw2 = 2 * TMO_E;
        gap_fixed = W_G; gap_first_n = 16;
        chained_job(12, 80 * TMO + 40000, "pending request + trickling beats must not time out");
        // D: write accept W_A + ack W_A later
        no_injection; set_profile(100, 0, 0, 0, 100, W_A, W_A); wq_dw = W_A;
        chained_job(13, 20 * TMO + 40000, "write accept + ack waits must not time out");
        // E: write accept stalled just below the limit
        no_injection; set_profile(100, 0, 0, 0, 100, 1, 1); wq_dw = W_C;
        chained_job(14, 20 * TMO + 40000, "write accept stall below the limit tolerated");
        // F: read data gaps just below the limit between the first beats
        no_injection; set_profile(100, 2, 2, 0, 100, 1, 1); gap_fixed = W_C; gap_first_n = 3;
        chained_job(15, 20 * TMO + 40000, "beat gaps below the limit tolerated");
        section("T6");

        // ---- T7: stray read beats (the executor accepts only what it requested)
        stray_test(0, "stray beat before the first request -> 0x0B");
        stray_test(1, "stray beat between two requests -> 0x0B");
        stray_test(2, "stray beat after the last beat -> job unaffected");
        section("T7");

        if (!lite) begin
            // ---- N1: refused ops and geometry, no DDR traffic, fault 0x02 within 3 cycles
            use_case(0); no_injection; set_profile(100, 0, 0, 0, 100, 1, 1);
            bad_start(4'd2, 4'd0, 8'd64, 8'd64, 10'd24, 10'd40, 10'd24, 10'd40, cur_src, cur_dst, "LIF refused with 0x02");
            bad_start(4'd0, 4'd0, 8'd96, 8'd96, 10'd1, 10'd1, 10'd6, 10'd6, cur_src, cur_dst, "CONV op refused with 0x02");
            bad_start(4'd5, 4'd0, 8'd96, 8'd96, 10'd1, 10'd1, 10'd6, 10'd6, cur_src, cur_dst, "SPIKE op refused with 0x02");
            bad_start(4'd6, 4'd0, 8'd96, 8'd96, 10'd1, 10'd1, 10'd6, 10'd6, cur_src, cur_dst, "HEAD op refused with 0x02");
            bad_start(4'd15, 4'd15, 8'd96, 8'd96, 10'd1, 10'd1, 10'd6, 10'd6, cur_src, cur_dst, "reserved op refused with 0x02");
            bad_start(4'd3, 4'd4, 8'd96, 8'd96, 10'd1, 10'd1, 10'd6, 10'd6, cur_src, cur_dst, "MEAN with ADD profile refused");
            bad_start(4'd1, 4'd5, 8'd96, 8'd96, 10'd1, 10'd1, 10'd6, 10'd6, cur_src, cur_dst, "ADD with MEAN36 profile refused");
            bad_start(4'd4, 4'd5, 8'd48, 8'd48, 10'd24, 10'd40, 10'd12, 10'd20, cur_src, cur_dst, "UP2X with MEAN36 profile refused");
            bad_start(4'd3, 4'd6, 8'd96, 8'd96, 10'd1, 10'd40, 10'd2, 10'd40, cur_src, cur_dst, "MEAN2 C=96 refused");
            bad_start(4'd3, 4'd5, 8'd95, 8'd96, 10'd1, 10'd1, 10'd6, 10'd6, cur_src, cur_dst, "C=95 refused");
            bad_start(4'd3, 4'd5, 8'd96, 8'd95, 10'd1, 10'd1, 10'd6, 10'd6, cur_src, cur_dst, "Cin=95 refused");
            bad_start(4'd3, 4'd5, 8'd96, 8'd96, 10'd2, 10'd1, 10'd6, 10'd6, cur_src, cur_dst, "H=2 refused");
            bad_start(4'd3, 4'd5, 8'd96, 8'd96, 10'd1, 10'd2, 10'd6, 10'd6, cur_src, cur_dst, "W=2 refused");
            bad_start(4'd3, 4'd5, 8'd96, 8'd96, 10'd1, 10'd1, 10'd5, 10'd6, cur_src, cur_dst, "in_h=5 refused");
            bad_start(4'd3, 4'd5, 8'd96, 8'd96, 10'd1, 10'd1, 10'd6, 10'd7, cur_src, cur_dst, "in_w=7 refused");
            bad_start(4'd3, 4'd5, 8'd96, 8'd96, 10'd1, 10'd1, 10'd6, 10'd6, cur_src + 32'd4, cur_dst, "src base +4 refused");
            bad_start(4'd3, 4'd5, 8'd96, 8'd96, 10'd1, 10'd1, 10'd6, 10'd6, cur_src + 32'd31, cur_dst, "src base +31 refused");
            bad_start(4'd3, 4'd5, 8'd96, 8'd96, 10'd1, 10'd1, 10'd6, 10'd6, cur_src, cur_dst + 32'd8, "dst base +8 refused");
            bad_start(4'd3, 4'd5, 8'd96, 8'd96, 10'd1, 10'd1, 10'd6, 10'd6, cur_src, cur_dst + 32'd1, "dst base +1 refused");
            recover_and_run(1);
            section("N1");

            // ---- N2: nc_start while busy (running) and while the completion is pending -> 0x0B
            prep_run(10); set_profile(100, 2, 4, 0, 100, 1, 2);
            t_start = cyc + 1; pulse_start; wait_cycles(20);
            set_good_fields; pulse_start;
            expect_fault(8'h0B, 20, "start while running -> 0x0B");
            recover_and_run(10);
            prep_run(10); t_start = cyc + 1; pulse_start;
            wait_done_or_fault(40000);
            chk(run_res == 0, "node done before the second start");
            set_good_fields; pulse_start;
            expect_fault(8'h0B, 20, "start while done pending -> 0x0B");
            recover_and_run(10);
            prep_run(10); set_profile(100, 2, 4, 0, 100, 1, 2);        // a 2-cycle start pulse = start while busy
            t_start = cyc + 1;
            @(negedge clk); nc_start = 1'b1;
            @(negedge clk);                                            // still high: the second start cycle
            @(negedge clk); nc_start = 1'b0; scramble_fields;
            expect_fault(8'h0B, 20, "2-cycle start pulse -> 0x0B");
            recover_and_run(10);
            section("N2");
        end

        // ---- N3: DDR read errors (0x07, within 3 cycles) and wrong rd_last (0x0B) at every beat
        if (lite) begin
            t_rderr(0, 0); t_rderr(15, 0); t_rderr(16, 0); t_rderr(107, 1);
            t_lastbad(15, 0); t_lastbad(107, 1);
        end else begin
            for (j = 0; j < 108; j = j + 1) t_rderr(j, (j == 107) ? 1 : 0);
            for (j = 0; j < 108; j = j + 1) t_lastbad(j, (j == 107) ? 1 : 0);
        end
        section("N3");

        // ---- N4: no beat returned for DMA_TIMEOUT cycles -> 0x07 at the limit; request never accepted -> 0x07;
        // write ack missing -> 0x07; write beat never accepted -> 0x07
        prep_run(10); inj_stall_at = 7;
        t_start = cyc + 1; pulse_start;
        expect_fault(8'h07, 3 * TMO_E + 3000, "no beat returned -> fault 0x07");
        chk((t_fault_seen - t_last_ddr) >= TMO_E && (t_fault_seen - t_last_ddr) <= TMO_E + 8, "read timeout fires at the limit");
        $display("INFO: read no-return fault %0d cycles after the last DDR event", t_fault_seen - t_last_ddr);
        recover_and_run(11);
        prep_run(10); rq_block = 1;
        t_start = cyc + 1; pulse_start_t;
        expect_fault(8'h07, 3 * TMO_E + 3000, "request never accepted -> fault 0x07");
        chk((t_fault_seen - t_pulse) >= TMO_E && (t_fault_seen - t_pulse) <= TMO_E + 10, "request timeout fires at the limit");
        $display("INFO: request-accept fault %0d cycles after the start", t_fault_seen - t_pulse);
        recover_and_run(11);
        prep_run(10); inj_noack_at = 1;
        t_start = cyc + 1; pulse_start;
        expect_fault(8'h07, 6 * TMO_E + 3000, "write ack missing -> fault 0x07");
        chk((t_fault_seen - t_last_ddr) >= TMO_E && (t_fault_seen - t_last_ddr) <= TMO_E + 8, "write ack timeout fires at the limit");
        $display("INFO: write no-ack fault %0d cycles after the last DDR event", t_fault_seen - t_last_ddr);
        recover_and_run(14);
        prep_run(10); wq_block = 1;
        t_start = cyc + 1; pulse_start;
        expect_fault(8'h07, 6 * TMO_E + 3000, "write beat never accepted -> fault 0x07");
        chk(t_wq_first != 0 && (t_fault_seen - t_wq_first) >= TMO_E && (t_fault_seen - t_wq_first) <= TMO_E + 10,
            "write-accept timeout fires at the limit");
        chk(wr_total == 0, "no write beat accepted");
        $display("INFO: write-accept fault %0d cycles after the first write offer", t_fault_seen - t_wq_first);
        recover_and_run(14);
        section("N4");

        // ---- N5: write error (0x07, within 3 cycles) on every write at several ack latencies; late wr_err
        if (lite) begin
            t_wrerr(0, 1, 0); t_wrerr(1, 8, 0); t_wrerr(2, 15, 1);
        end else begin
            for (wl = 0; wl < 4; wl = wl + 1)
                for (j = 0; j < 3; j = j + 1)
                    t_wrerr(j, 1 + 7 * wl, (wl == 3 && j == 2) ? 1 : 0);
        end
        t_wrerr_late;
        section("N5");

        // ---- N6: negative S8 sample -> numeric fault 0x09 (each lane, every beat; all positions with +LONG)
        t_neg(0); t_neg(1451); t_neg(3455);
        if (!lite) t_neg_sweep;
        section("N6");

        // ---- N7: stray write completion in RUN -> 0x0B; a lone wr_err pulse is ignored
        prep_run(10);
        t_start = cyc + 1; pulse_start; wait_cycles(30);
        inj_stray = 1'b1;
        expect_fault(8'h0B, 20, "stray write completion -> 0x0B");
        recover_and_run(10);
        use_case(10); arm_models; no_injection; set_good_fields; mon_en = 1'b1;
        set_profile(100, 2, 4, 0, 100, 1, 3);
        t_start = cyc + 1; pulse_start; wait_cycles(30);
        inj_stray_err = 1'b1;
        wait_done_or_fault(40000);
        chk(run_res == 0, "lone wr_err pulse without completion is ignored");
        pop_done(0);
        compare_mem("memory == reference after lone wr_err");
        mon_en = 1'b0;
        section("N7");

        // ---- N8: dp reset at many points of the run (fill, emission, write, done pending); 1-cycle reset + restart
        if (lite) begin
            for (j = 0; j < 3; j = j + 1) t_midreset(reset_offs[3 * j + 1], 1 + (j % 3), 10 + (j % 3));
            for (j = 0; j < 8; j = j + 1) t_reset_restart(reset_offs[j] % 400);
        end else begin
            for (j = 0; j < 12; j = j + 1) t_midreset(reset_offs[j], 1 + (j % 3), 10 + (j % 3));
            if (long_run) begin
                for (j = 0; j < 420; j = j + 1) t_reset_restart(j);
            end else begin
                for (j = 0; j < 420; j = j + 7) t_reset_restart(j);
            end
        end
        section("N8");

        // ---- N9: completion popped in the very cycle it appears (done_ready held high)
        use_case(2); arm_models; no_injection; set_good_fields; mon_en = 1'b0;
        set_profile(100, 0, 3, 0, 100, 1, 3);
        nc_done_ready = 1'b1;
        t_start = cyc + 1; pulse_start;
        wait_done_or_fault(40000);
        chk(run_res == 0, "node completes with done_ready held high");
        wait_cycles(3);
        chk_idle("idle right after the immediate pop");
        compare_mem("memory == reference with done_ready high");
        nc_done_ready = 1'b0;
        section("N9");

        // ---- N10: X on the hand-off fields
        t_xfields;
        section("N10");

`ifndef NC_NO_WHITEBOX
        // ---- N11: defensive frontend checks (white-box injection)
        inj_fe_flag(0, 100, 8'h09, "frontend fault -> 0x09");
        inj_fe_flag(0, 7, 8'h09, "frontend fault early -> 0x09");
        inj_fe_flag(1, 100, 8'h0B, "frontend done while busy -> 0x0B");
        inj_result(0, 0, "result group mismatch (first) -> 0x0B");
        inj_result(0, 5, "result group mismatch (sixth) -> 0x0B");
        inj_result(1, 2, "result lane mask not all ones -> 0x0B");
        inj_result(2, 3, "result tag mismatch -> 0x0B");
        inj_result(3, 1, "result lane error flag -> 0x09");
        inj_result(4, 0, "ninth frontend result -> 0x0B");
        recover_and_run(15);
        section("N11");
`endif
        end
        if (TMO_E >= 16) begin : ext_ops_suite
            integer ei, ej, ek, eb, nbytes, obytes;
            reg signed [7:0] sa, sb;
            reg signed [63:0] ra, rb, rsum;
            reg [7:0] exp_b;
            reg [31:0] srca, srcb, dsta;
            // ---- N12: ADD (coarse s5_b1_add non-32B-aligned + C=5 odd + fault checks)
            do_reset(2); no_injection; mon_en = 1'b0;
            srca = HEAP; srcb = HEAP + 32'd32768; dsta = HEAP + 32'd65536;
            nbytes = 128 * 12 * 20;
            for (ei = 0; ei < nbytes; ei = ei + 1) begin
                sa = $signed(((ei * 37 + 13) & 8'hFF) ^ ((ei >> 5) & 8'hAA));
                sb = $signed(((ei * 53 - 71) & 8'hFF) ^ ((ei >> 3) & 8'h55));
                mem[(srca - HEAP + ei) >> 5][8 * (ei & 31) +: 8] = sa;
                mem[(srcb - HEAP + ei) >> 5][8 * (ei & 31) +: 8] = sb;
                mem[(dsta - HEAP + ei) >> 5][8 * (ei & 31) +: 8] = 8'hA5;
            end
            arm_models;
            set_profile(75, 0, 4, 25, 75, 1, 4);
            nc_node = 8'd17; nc_op = 4'd1; nc_profile = 4'd4; nc_flags = 8'h00;
            nc_c = 8'd128; nc_h = 10'd12; nc_w = 10'd20;
            nc_cin = 8'd128; nc_in_h = 10'd12; nc_in_w = 10'd20;
            nc_src = srca; nc_srcb = srcb; nc_dst = dsta;
            nc_pw0 = (24'd7412845) | (32'd23 << 24);
            nc_pw1 = (24'd696169)  | (32'd20 << 24);
            nc_fcfg = {32'd0, 32'h0000_C001, 96'h11223344_55667788_99AABBCC, 64'hCAFE0001_00000001, 128'd0, 64'h00000000_00000011, 96'h11223344_55667788_99AABBCC,
                       32'h1A000011, 32'h0000_D001, 32'h0000_E001, 32'h0000_F001, 32'h0000_C001, 64'h00000000_00000011, 64'hCAFE0001_00000001, 32'h01000011};
            pulse_start_t;
            wait_done_or_fault(300000);
            chk(run_res == 0, "ADD s5_b1_add completes");
            pop_done(0);
            for (ei = 0; ei < nbytes; ei = ei + 1) begin : add_chk0
                reg signed [63:0] sa64, sb64, ma_s, mb_s, qa, qb, rem_a, rem_b, h_a, h_b;
                sa = $signed(mem[(srca - HEAP + ei) >> 5][8 * (ei & 31) +: 8]);
                sb = $signed(mem[(srcb - HEAP + ei) >> 5][8 * (ei & 31) +: 8]);
                sa64 = sa; sb64 = sb;
                ma_s = (sa64 < 0) ? (-sa64 * 64'sd7412845) : (sa64 * 64'sd7412845);
                mb_s = (sb64 < 0) ? (-sb64 * 64'sd696169)  : (sb64 * 64'sd696169);
                qa = ma_s >> 23; rem_a = ma_s & ((64'sd1 << 23) - 64'sd1); h_a = 64'sd1 << 22;
                if (rem_a > h_a || (rem_a == h_a && qa[0])) qa = qa + 1;
                ra = (sa64 < 0) ? -qa : qa;
                qb = mb_s >> 20; rem_b = mb_s & ((64'sd1 << 20) - 64'sd1); h_b = 64'sd1 << 19;
                if (rem_b > h_b || (rem_b == h_b && qb[0])) qb = qb + 1;
                rb = (sb64 < 0) ? -qb : qb;
                rsum = ra + rb;
                if (rsum > 127) exp_b = 8'd127; else if (rsum < -128) exp_b = 8'h80; else exp_b = rsum[7:0];
                if (mem[(dsta - HEAP + ei) >> 5][8 * (ei & 31) +: 8] !== exp_b) begin
                    chk(1'b0, "ADD s5_b1_add byte mismatch");
                    disable add_chk0;
                end
            end
            chk(1'b1, "ADD s5_b1_add 30720B verified");

            srca = HEAP + 32'd1024; srcb = HEAP + 32'd2048; dsta = HEAP + 32'd3072;
            nbytes = 5 * 3 * 7;
            for (ei = 0; ei < 128; ei = ei + 1) begin
                mem[(dsta - HEAP + ei) >> 5][8 * (ei & 31) +: 8] = 8'h5A;
                if (ei < nbytes) begin
                    mem[(srca - HEAP + ei) >> 5][8 * (ei & 31) +: 8] = (ei & 1) ? -8'sd100 : 8'sd110;
                    mem[(srcb - HEAP + ei) >> 5][8 * (ei & 31) +: 8] = (ei % 3 == 0) ? 8'sd90 : -8'sd80;
                end
            end
            arm_models; set_profile(100, 0, 2, 0, 100, 1, 2);
            nc_node = 8'd1; nc_op = 4'd1; nc_profile = 4'd4; nc_flags = 8'h00;
            nc_c = 8'd5; nc_h = 10'd3; nc_w = 10'd7;
            nc_src = srca; nc_srcb = srcb; nc_dst = dsta;
            nc_pw0 = 32'h00800000 | (32'd23 << 24);
            nc_pw1 = 32'h00800000 | (32'd23 << 24);
            nc_fcfg = 840'd0;
            pulse_start_t; wait_done_or_fault(30000);
            chk(run_res == 0, "ADD C=5 H=3 W=7 completes");
            pop_done(0);
            for (ei = 0; ei < nbytes; ei = ei + 1) begin
                sa = $signed(mem[(srca - HEAP + ei) >> 5][8 * (ei & 31) +: 8]);
                sb = $signed(mem[(srcb - HEAP + ei) >> 5][8 * (ei & 31) +: 8]);
                rsum = sa + sb;
                exp_b = (rsum > 127) ? 8'd127 : ((rsum < -128) ? 8'h80 : rsum[7:0]);
                chk(mem[(dsta - HEAP + ei) >> 5][8 * (ei & 31) +: 8] == exp_b, "ADD C=5 byte match");
            end
            for (ei = nbytes; ei < 128; ei = ei + 1)
                chk(mem[(dsta - HEAP + ei) >> 5][8 * (ei & 31) +: 8] == 8'h5A, "ADD tail byte untouched");

            arm_models; set_profile(100, 0, 0, 0, 100, 1, 1);
            nc_node = 8'd1; nc_op = 4'd1; nc_profile = 4'd4; nc_flags = 8'h01;
            nc_c = 8'd5; nc_h = 10'd3; nc_w = 10'd7; nc_cin = 8'd5; nc_in_h = 10'd3; nc_in_w = 10'd7;
            nc_src = srca; nc_srcb = srcb; nc_dst = dsta;
            nc_pw0 = 32'h00800000 | (32'd23 << 24);
            nc_pw1 = 32'h00800000 | (32'd23 << 24);
            pulse_start_t; wait_done_or_fault(40);
            chk(run_res == 1 && nc_fault_code == 8'h02, "ADD flags[0]=RELU -> 0x02");
            do_reset(2);
            arm_models; set_profile(100, 0, 0, 0, 100, 1, 1);
            nc_node = 8'd1; nc_op = 4'd1; nc_profile = 4'd4; nc_flags = 8'h00;
            nc_c = 8'd5; nc_h = 10'd3; nc_w = 10'd7; nc_cin = 8'd5; nc_in_h = 10'd3; nc_in_w = 10'd7;
            nc_src = srca; nc_srcb = srcb; nc_dst = dsta;
            nc_pw0 = (32'd56 << 24) | 32'd1;
            nc_pw1 = 32'h00800000 | (32'd23 << 24);
            pulse_start_t; wait_done_or_fault(40);
            chk(run_res == 1 && nc_fault_code == 8'h09, "ADD sh_a=56 -> 0x09");
            do_reset(2);
            section("N12");

            // ---- N13: UP2X (p5_up 48x12x20 -> 48x24x40, plus C=3 in=2x3 -> out=4x6)
            srca = HEAP; dsta = HEAP + 32'd16384;
            nbytes = 48 * 12 * 20; obytes = 48 * 24 * 40;
            for (ei = 0; ei < nbytes; ei = ei + 1)
                mem[(srca - HEAP + ei) >> 5][8 * (ei & 31) +: 8] = (ei * 29 + 7) & 8'hFF;
            for (ei = 0; ei < obytes + 64; ei = ei + 1)
                mem[(dsta - HEAP + ei) >> 5][8 * (ei & 31) +: 8] = 8'h3C;
            arm_models; set_profile(80, 0, 3, 20, 80, 1, 3);
            nc_node = 8'd31; nc_op = 4'd4; nc_profile = 4'd7; nc_flags = 8'h02;
            nc_c = 8'd48; nc_h = 10'd24; nc_w = 10'd40;
            nc_cin = 8'd48; nc_in_h = 10'd12; nc_in_w = 10'd20;
            nc_src = srca; nc_dst = dsta;
            pulse_start_t; wait_done_or_fault(300000);
            chk(run_res == 0, "UP2X p5_up completes");
            pop_done(0);
            for (ei = 0; ei < 48; ei = ei + 1) begin : up_chk0
                for (ej = 0; ej < 24; ej = ej + 1)
                    for (ek = 0; ek < 40; ek = ek + 1) begin
                        eb = ((ei * 12 + (ej >> 1)) * 20 + (ek >> 1));
                        exp_b = mem[(srca - HEAP + eb) >> 5][8 * (eb & 31) +: 8];
                        eb = ((ei * 24 + ej) * 40 + ek);
                        if (mem[(dsta - HEAP + eb) >> 5][8 * (eb & 31) +: 8] !== exp_b) begin
                            chk(1'b0, "UP2X p5_up byte mismatch");
                            disable up_chk0;
                        end
                    end
            end
            chk(1'b1, "UP2X p5_up 46080B verified");

            srca = HEAP + 32'd512; dsta = HEAP + 32'd4096;
            nbytes = 3 * 2 * 3; obytes = 3 * 4 * 6;
            for (ei = 0; ei < nbytes; ei = ei + 1)
                mem[(srca - HEAP + ei) >> 5][8 * (ei & 31) +: 8] = ei[7:0] + 8'h11;
            for (ei = 0; ei < 96; ei = ei + 1)
                mem[(dsta - HEAP + ei) >> 5][8 * (ei & 31) +: 8] = 8'h7E;
            arm_models; set_profile(100, 0, 1, 0, 100, 1, 1);
            nc_node = 8'd31; nc_op = 4'd4; nc_profile = 4'd7; nc_flags = 8'h02;
            nc_c = 8'd3; nc_h = 10'd4; nc_w = 10'd6;
            nc_cin = 8'd3; nc_in_h = 10'd2; nc_in_w = 10'd3;
            nc_src = srca; nc_dst = dsta;
            pulse_start_t; wait_done_or_fault(20000);
            chk(run_res == 0, "UP2X odd C=3 in=2x3 completes");
            pop_done(0);
            for (ei = 0; ei < 3; ei = ei + 1)
                for (ej = 0; ej < 4; ej = ej + 1)
                    for (ek = 0; ek < 6; ek = ek + 1) begin
                        eb = ((ei * 2 + (ej >> 1)) * 3 + (ek >> 1));
                        exp_b = mem[(srca - HEAP + eb) >> 5][8 * (eb & 31) +: 8];
                        eb = ((ei * 4 + ej) * 6 + ek);
                        chk(mem[(dsta - HEAP + eb) >> 5][8 * (eb & 31) +: 8] == exp_b, "UP2X odd byte match");
                    end
            for (ei = obytes; ei < 96; ei = ei + 1)
                chk(mem[(dsta - HEAP + ei) >> 5][8 * (ei & 31) +: 8] == 8'h7E, "UP2X tail untouched");
            bad_start(4'd4, 4'd7, 8'd48, 8'd47, 10'd24, 10'd40, 10'd12, 10'd20, cur_src, cur_dst, "UP2X Cin!=C -> 0x02");
            bad_start(4'd4, 4'd7, 8'd48, 8'd48, 10'd25, 10'd40, 10'd12, 10'd20, cur_src, cur_dst, "UP2X H!=2*in_h -> 0x02");
            section("N13");

            // ---- N14: MEAN2 (C=128 in=2x40 -> 1x40, group-10 mask 0x0FF, negative -> 0x09)
            srca = HEAP; dsta = HEAP + 32'd16384;
            nbytes = 128 * 2 * 40; obytes = 128 * 1 * 40;
            for (ei = 0; ei < 128; ei = ei + 1)
                for (ej = 0; ej < 2; ej = ej + 1)
                    for (ek = 0; ek < 40; ek = ek + 1) begin
                        eb = (ei * 2 + ej) * 40 + ek;
                        mem[(srca - HEAP + eb) >> 5][8 * (eb & 31) +: 8] = ((ei * 7 + ej * 19 + ek * 3) & 7'h7F);
                    end
            for (ei = 0; ei < obytes; ei = ei + 1)
                mem[(dsta - HEAP + ei) >> 5][8 * (ei & 31) +: 8] = 8'hFF;
            arm_models; set_profile(80, 0, 3, 15, 80, 1, 3);
            nc_node = 8'd81; nc_op = 4'd3; nc_profile = 4'd6; nc_flags = 8'h02;
            nc_c = 8'd128; nc_h = 10'd1; nc_w = 10'd40;
            nc_cin = 8'd128; nc_in_h = 10'd2; nc_in_w = 10'd40;
            nc_src = srca; nc_dst = dsta;
            pulse_start_t; wait_done_or_fault(300000);
            chk(run_res == 0, "MEAN2 completes");
            pop_done(0);
            for (ei = 0; ei < 128; ei = ei + 1) begin : m2_chk
                for (ek = 0; ek < 40; ek = ek + 1) begin : m2_c2
                    reg [7:0] a0, a1;
                    reg [8:0] sum2;
                    a0 = mem[(srca - HEAP + ei*80 + ek) >> 5][8 * ((ei*80 + ek) & 31) +: 8];
                    a1 = mem[(srca - HEAP + ei*80 + 40 + ek) >> 5][8 * ((ei*80 + 40 + ek) & 31) +: 8];
                    sum2 = {1'b0, a0} + {1'b0, a1} + 9'd1;
                    eb = ei * 40 + ek;
                    if (mem[(dsta - HEAP + eb) >> 5][8 * (eb & 31) +: 8] !== sum2[8:1]) begin
                        chk(1'b0, "MEAN2 byte mismatch");
                        disable m2_chk;
                    end
                end
            end
            chk(1'b1, "MEAN2 5120B verified");
            eb = 127 * 80 + 79;
            mem[(srca - HEAP + eb) >> 5][8 * (eb & 31) +: 8] = 8'h80;
            arm_models; set_profile(100, 0, 1, 0, 100, 1, 1);
            nc_node = 8'd81; nc_op = 4'd3; nc_profile = 4'd6; nc_flags = 8'h02;
            nc_c = 8'd128; nc_h = 10'd1; nc_w = 10'd40;
            nc_cin = 8'd128; nc_in_h = 10'd2; nc_in_w = 10'd40;
            nc_src = srca; nc_dst = dsta;
            pulse_start_t; wait_done_or_fault(300000);
            chk(run_res == 1 && nc_fault_code == 8'h09, "MEAN2 ch127 negative -> 0x09");
            do_reset(2);
            mem[(srca - HEAP + eb) >> 5][8 * (eb & 31) +: 8] = 8'h22;
            arm_models; set_profile(100, 0, 1, 0, 100, 1, 1);
            nc_node = 8'd81; nc_op = 4'd3; nc_profile = 4'd6; nc_flags = 8'h02;
            nc_c = 8'd128; nc_h = 10'd1; nc_w = 10'd40;
            nc_cin = 8'd128; nc_in_h = 10'd2; nc_in_w = 10'd40;
            nc_src = srca; nc_dst = dsta;
            pulse_start_t; wait_done_or_fault(300000);
            chk(run_res == 0, "MEAN2 clean recovery after 0x09 fault");
            pop_done(0);
            section("N14");
        end
        wait_cycles(10);
        if (errors == 0) begin
            $display("TB_P10_NONCONV_EXEC: PASS checks=%0d errors=0", checks);
            $finish;
        end else begin
            $display("TB_P10_NONCONV_EXEC: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "failures");
        end
    end
    initial begin
        #1_000_000_000;
        $display("TB_P10_NONCONV_EXEC: FAIL timeout");
        $fatal(1, "timeout");
    end
endmodule
