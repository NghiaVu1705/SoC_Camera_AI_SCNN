// tb_p10_nonconv_exec.v - INDEPENDENT testbench of eits_p10_nonconv_exec (BLOCK NC, first slice MEAN36 =
// helmet node 58 "gap6", RTL Plan P12-07a / Verification Plan VM-18 start; contract S7.1 "second testbench").
//
// Written from the Phase-12 contract (S1.7 hand-off, S2.1-S2.3 requester rules, S3 "Common", S4.4, S6.2 beat counts,
// S7.4) and the Spec v2.4 (MEAN36 arithmetic, negative lane = error) plus the interface notes of the block; the DUT RTL
// beyond its port list, the author testbench and the author tools were NOT read.  Expected values come only from
// Verification/oracle/p10_nc_ref.py (floor((sum+18)/36), cross-checked against the golden node 58 and the Spec
// hardware form); memory model = Verification/engine/p10_nc_mem_model.v (own engine-master DDR model).
// Plusargs: +VECDIR=<dir> (nc_cfg.hex, nc_in.hex256, nc_exp.hex256 made by p10_nc_ref.py gen; missing = FAIL),
//           +QUICK (about 1/3 of the sweeps), +FAILFAST (stop at the first failed check), +SEED=<n>,
//           +NEGALL (negative byte at every one of the 3456 input positions), +ONLY=<g> (power-up + group g only).
//           Verdict: 'TB_P10_NONCONV_EXEC: PASS checks=N errors=0' / 'FAIL ...'; $fatal (non-zero exit) on failure.
//           Hierarchical references exist only to the memory model.
// Qualification of this testbench (run_nonconv_exec_tb.sh --mutants): it must PASS on the behavioural reference DUT
// p10_nc_ref_dut.v (MUT 0, written from the contract, not from the author RTL) and FAIL on every one of its 59
// single-defect mutants.  tb_p10_nonconv_exec_vlinit.v is the lean companion for a Verilator run with random initial
// register values (run_nonconv_exec_tb.sh --verilator).
// Memory profiles used (set_prof): 0 ideal (latency 0, ack 1), 1 S6 model (read latency 12, ack 12), 2 light random,
// 3 heavy random (25% request/write ready, latency 0..40, 50% beat gaps, ack 1..60), 4 bursty (90% beat gaps), 5 slow
// write acks, 6 every wait 900 cycles, 7 900-cycle gaps between the first six beats; junk on the shared read bus while
// rd_valid = 0 in profiles 2..7; placements 0..12 are directed (real heap addresses, 4 KiB / 64 KiB / 256 MiB / 2 GiB
// carries, top and bottom of the address space, dst adjacent to src), the others random in a 1 MiB window anywhere in
// the 32-bit space.
//
// REQUIREMENT / CHECK MAP (id: requirement -> where checked)
//  ARITH   S7.4/Spec: every one of the 96 results = floor((sum+18)/36) of its 36 bytes, bit exact; 142 datasets incl.
//          exhaustive sum sweep 0..4572, rounding steps, byte-position walk, channel-boundary patterns  -> check_result
//  GOLD    helmet golden node 58 (case00, case01) bit exact, all memory profiles                          -> check_result
//  RDCOV   S7.4/S6.2: exactly 108 beats = 3,456 B contiguous from nc_src_a_base read once each, nothing outside,
//          also across 4 KiB / 64 KiB / 256 MiB / 2 GiB boundaries and at low/high addresses                -> mem model
//  RDREQ   S2.1/S2.2: request 1..16 beats, 32 B aligned, <=16 outstanding                                   -> mem model
//  WRCOV   S7.4/S6.2: exactly 96 B written to nc_dst_base once each (3 beats), mask polarity 1 = write, no byte
//          outside, memory around the result untouched                                                      -> mem model + snapshot
//  WRREQ   S2.2: write beats aligned, <=16 beats per request, consecutive addresses                         -> mem model
//  STAB    S3 common: valid + payload held stable until ready (rq_*, wq_*)                                  -> mem model
//  DONEACK S4.4: nc_done_valid only after all three write acks; result visible in memory at that cycle      -> monitor
//  DONEHOLD S3 common: completion held until popped, exactly one completion per job, drops after the pop    -> monitor
//  BUSY    S1.7: nc_busy from the accepted start until the pop                                             -> monitor
//  IDLE    S1.7: idle after reset / pop, start accepted when idle, next start right after busy falls        -> run_*
//  REG     S1.7 (b): rd_ready is a register (no comb. path from rd_valid/data/last/error), rq_valid does not depend on
//          rq_ready, wq_* not on wq_ready, nc_done_valid not on nc_done_ready (mid-cycle flip probe)         -> probe
//  FLTOP/FLTGEO  unimplemented op/profile (all 255 other combinations), wrong geometry (every single-bit flip of
//          c/cin/h/w/in_h/in_w, +-1, 0), misaligned base (every low address bit): nc_fault 0x02 within 4 cycles of
//          nc_start, no DDR traffic                                                                         -> G10/G11
//  FLTRD   rd_error -> 0x07 (every request, every beat position; shared-bus junk with rd_valid=0 ignored)  -> G7
//  FLTWR   wr_err -> 0x07 (with the done pulse / ahead of it / one cycle after the last one, every request)   -> G8
//  FLTTO   S1.4: no beat/ack for DMA_TIMEOUT=1024 cycles -> 0x07 within [1004,1048]; no fault for waits of 900..1015 cycles -> G5/G6
//  FLTNEG  Spec: negative S8 lane = error -> 0x09, completion never raised                                  -> G9
//  FLTINT  0x0B: rd_last at the wrong beat, beat without request, completion without write, start while busy -> G12
//  FLTSTK  S3 common: fault sticky until dp reset, nc_fault_code stable, busy stays, no done, no new DDR      -> monitor
//  RST     S1.3: dp reset in every state (sweep over the whole job incl. done pending), idle outputs, clean next job,
//          nc_start presented during the reset ignored                                                       -> G13
//  PROG    S1.4: one nc_progress pulse per transferred DDR beat (4-cycle bound), none while idle, none heartbeat while
//          the DDR is silent (600..1024 cycles)                                                             -> monitor
//  X       no X/Z on control outputs, on payload while valid, nor in results (first job right after power-up) -> monitor
//  CYC     S6/S7.4: start -> done_valid <= 404 cycles with the S6 memory model (read latency 12, ack 12)    -> run_pos
// NOT covered: nc_progress for internal work units (not observable at the ports), the exact request split (contract
// leaves it open), area/timing (Yosys / Verilator are separate steps), ADD/UP2X/MEAN2/LIF behaviour (later slices;
// they must fault 0x02 until then, checked in G10), DDR byte-enable partial writes (the executor writes whole beats).
`timescale 1ns/1ps
`define CHK(ID, COND, MSG) begin nchk = nchk + 1; id_n[ID] = id_n[ID] + 1; if (!(COND)) fail_chk(ID, MSG); end

module tb_p10_nonconv_exec;
    // ------------------------------------------------------------------ requirement ids
    localparam integer ID_ARITH = 0, ID_GOLD = 1, ID_RDCOV = 2, ID_RDREQ = 3, ID_WRCOV = 4, ID_WRREQ = 5,
                       ID_STAB = 6, ID_DONEACK = 7, ID_DONEHOLD = 8, ID_BUSY = 9, ID_IDLE = 10, ID_REG = 11,
                       ID_FLTOP = 12, ID_FLTGEO = 13, ID_FLTRD = 14, ID_FLTWR = 15, ID_FLTTO = 16,
                       ID_FLTNEG = 17, ID_FLTINT = 18, ID_FLTSTK = 19, ID_RST = 20, ID_PROG = 21, ID_X = 22,
                       ID_CYC = 23, ID_JOB = 24, ID_NOFLT = 25, NID = 26;

    function automatic string idname(input integer id);
        case (id)
            0: idname = "ARITH";    1: idname = "GOLD";     2: idname = "RDCOV";    3: idname = "RDREQ";
            4: idname = "WRCOV";    5: idname = "WRREQ";    6: idname = "STAB";     7: idname = "DONEACK";
            8: idname = "DONEHOLD"; 9: idname = "BUSY";     10: idname = "IDLE";    11: idname = "REG";
            12: idname = "FLTOP";   13: idname = "FLTGEO";  14: idname = "FLTRD";   15: idname = "FLTWR";
            16: idname = "FLTTO";   17: idname = "FLTNEG";  18: idname = "FLTINT";  19: idname = "FLTSTK";
            20: idname = "RST";     21: idname = "PROG";    22: idname = "X";       23: idname = "CYC";
            24: idname = "JOB";     25: idname = "NOFLT";
            default: idname = "?";
        endcase
    endfunction

    // ------------------------------------------------------------------ counters
    integer nchk, nerr, first_fail_id, job_no, cyc;
    integer id_n [0:31];
    integer id_e [0:31];
    reg     failfast, quick, negall, finished;
    reg [31:0] seed_arg;
    integer only_group;

    task print_summary;
        integer i;
        begin
            $display("TB_P10_NONCONV_EXEC: requirement coverage (checks / errors per id)");
            for (i = 0; i < NID; i = i + 1)
                $display("  %-9s checks=%0d errors=%0d", idname(i), id_n[i], id_e[i]);
        end
    endtask

    task finish_tb;
        begin
            if (!finished) begin
                finished = 1;
                print_summary;
                if (nerr == 0) begin
                    $display("TB_P10_NONCONV_EXEC: PASS checks=%0d errors=0", nchk);
                    $finish;
                end else begin
                    $display("TB_P10_NONCONV_EXEC: FAIL checks=%0d errors=%0d first=%0s", nchk, nerr,
                             idname(first_fail_id));
                    $fatal(1, "TB_P10_NONCONV_EXEC: FAIL");
                end
            end
        end
    endtask

    task fail_chk;
        input integer id;
        input string msg;
        begin
            nerr = nerr + 1;
            id_e[id] = id_e[id] + 1;
            if (first_fail_id < 0) first_fail_id = id;
            if (nerr <= 60)
                $display("TB_P10_NONCONV_EXEC: CHECK FAIL [%0s] t=%0t cyc=%0d job=%0d: %0s", idname(id), $time, cyc,
                         job_no, msg);
            if (failfast) finish_tb;
        end
    endtask

    task setup_fail;
        input string msg;
        begin
            $display("TB_P10_NONCONV_EXEC: SETUP ERROR: %0s", msg);
            nerr = nerr + 1;
            if (first_fail_id < 0) first_fail_id = ID_JOB;
            finish_tb;
        end
    endtask

    // ------------------------------------------------------------------ clock / DUT / model
    reg clk = 1'b0;
    always #10 clk = ~clk;

    reg         rst_n;
    reg         m_rst_n;
    reg         tb_abort;
    reg         abort_on_fault;
    reg         abort_fault_q;
    reg         nc_start;
    reg [7:0]   nc_node, nc_c, nc_cin, nc_flags;
    reg [3:0]   nc_op, nc_profile;
    reg [9:0]   nc_h, nc_w, nc_in_h, nc_in_w;
    reg [31:0]  nc_src_a_base, nc_dst_base, nc_src_b_base, nc_param_w0, nc_param_w1, nc_param_w2, nc_param_w3;
    reg [1:0]   nc_model;
    reg [15:0]  nc_frame_id;
    reg [839:0] nc_frame_cfg;
    reg         r_done_ready;
    wire        nc_busy, nc_done_valid, nc_fault, nc_progress;
    wire [7:0]  nc_fault_code;
    wire        rq_valid, rd_ready, wq_valid, wq_last;
    wire [31:0] rq_addr, wq_addr, wq_mask;
    wire [7:0]  rq_beats;
    wire [255:0] wq_data;
    wire        m_rq_ready, m_rd_valid, m_rd_last, m_rd_error, m_wq_ready, m_wr_done, m_wr_err;
    wire [255:0] m_rd_data;
    // mid-cycle flip probes (inputs of the DUT = model output ^ flip)
    reg         pf_rq, pf_rd, pf_wq, pf_dr, pf_wr;
    wire        d_rq_ready   = m_rq_ready ^ pf_rq;
    wire        d_rd_valid   = m_rd_valid ^ pf_rd;
    wire [255:0] d_rd_data   = m_rd_data ^ {256{pf_rd}};
    wire        d_rd_last    = m_rd_last ^ pf_rd;
    wire        d_rd_error   = m_rd_error ^ pf_rd;
    wire        d_wq_ready   = m_wq_ready ^ pf_wq;
    wire        d_done_ready = r_done_ready ^ pf_dr;
    wire        d_wr_done    = m_wr_done ^ pf_wr;
    wire        d_wr_err     = m_wr_err ^ pf_wr;
    wire        abort_to_model = tb_abort | (abort_on_fault & abort_fault_q);
    wire        exempt = ~rst_n | (nc_fault === 1'b1);

    always @(posedge clk) abort_fault_q <= (nc_fault === 1'b1);

`ifdef USE_REF_DUT
    p10_nc_ref_dut #(.DMA_TIMEOUT(1024), .MAX_WR_OUT(16), .MUT(`MUTANT)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .nc_start(nc_start), .nc_node(nc_node), .nc_op(nc_op), .nc_profile(nc_profile), .nc_c(nc_c), .nc_h(nc_h),
        .nc_w(nc_w), .nc_cin(nc_cin), .nc_in_h(nc_in_h), .nc_in_w(nc_in_w), .nc_src_a_base(nc_src_a_base),
        .nc_dst_base(nc_dst_base), .nc_flags(nc_flags), .nc_src_b_base(nc_src_b_base), .nc_param_w0(nc_param_w0),
        .nc_param_w1(nc_param_w1), .nc_param_w2(nc_param_w2), .nc_param_w3(nc_param_w3), .nc_model(nc_model),
        .nc_frame_id(nc_frame_id), .nc_frame_cfg(nc_frame_cfg),
        .nc_busy(nc_busy), .nc_done_valid(nc_done_valid), .nc_done_ready(d_done_ready), .nc_fault(nc_fault),
        .nc_fault_code(nc_fault_code), .nc_progress(nc_progress),
        .rq_valid(rq_valid), .rq_ready(d_rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(d_rd_valid), .rd_ready(rd_ready), .rd_data(d_rd_data), .rd_last(d_rd_last), .rd_error(d_rd_error),
        .wq_valid(wq_valid), .wq_ready(d_wq_ready), .wq_addr(wq_addr), .wq_data(wq_data), .wq_mask(wq_mask),
        .wq_last(wq_last), .wr_done(d_wr_done), .wr_err(d_wr_err)
    );
`else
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

    eits_p10_nonconv_exec #(.DMA_TIMEOUT(1024), .MAX_WR_OUT(16)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .nc_start(nc_start), .nc_node(nc_node), .nc_op(nc_op), .nc_profile(nc_profile), .nc_c(nc_c), .nc_h(nc_h),
        .nc_w(nc_w), .nc_cin(nc_cin), .nc_in_h(nc_in_h), .nc_in_w(nc_in_w), .nc_src_a_base(nc_src_a_base),
        .nc_dst_base(nc_dst_base), .nc_flags(nc_flags), .nc_src_b_base(nc_src_b_base), .nc_param_w0(nc_param_w0),
        .nc_param_w1(nc_param_w1), .nc_param_w2(nc_param_w2), .nc_param_w3(nc_param_w3), .nc_model(nc_model),
        .nc_frame_id(nc_frame_id), .nc_frame_cfg(nc_frame_cfg),
        .nc_busy(nc_busy), .nc_done_valid(nc_done_valid), .nc_done_ready(d_done_ready), .nc_fault(nc_fault),
        .nc_fault_code(nc_fault_code), .nc_progress(nc_progress),
        .rq_valid(rq_valid), .rq_ready(d_rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(d_rd_valid), .rd_ready(rd_ready), .rd_data(d_rd_data), .rd_last(d_rd_last), .rd_error(d_rd_error),
        .wq_valid(wq_valid), .wq_ready(d_wq_ready), .wq_addr(wq_addr), .wq_data(wq_data), .wq_mask(wq_mask),
        .wq_last(wq_last), .wr_done(d_wr_done), .wr_err(d_wr_err),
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
`endif

    p10_nc_mem_model u_mem (
        .clk(clk), .rst_n(m_rst_n), .abort(abort_to_model), .exempt(exempt),
        .rq_valid(rq_valid), .rq_ready(m_rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(m_rd_valid), .rd_ready(rd_ready), .rd_data(m_rd_data), .rd_last(m_rd_last), .rd_error(m_rd_error),
        .wq_valid(wq_valid), .wq_ready(m_wq_ready), .wq_addr(wq_addr), .wq_data(wq_data), .wq_mask(wq_mask),
        .wq_last(wq_last), .wr_done(m_wr_done), .wr_err(m_wr_err)
    );

    // ------------------------------------------------------------------ random numbers (xorshift32)
    reg [31:0] tbs, drs;
    function [31:0] urnd;
        input integer dummy;
        begin
            tbs = tbs ^ (tbs << 13);
            tbs = tbs ^ (tbs >> 17);
            tbs = tbs ^ (tbs << 5);
            urnd = tbs;
        end
    endfunction
    function [255:0] urnd_beat;
        input integer dummy;
        integer j;
        reg [255:0] v;
        begin
            v = 256'd0;
            for (j = 0; j < 8; j = j + 1) v = {v[223:0], urnd(0)};
            urnd_beat = v;
        end
    endfunction
    function [255:0] urnd_beat7;
        input integer dummy;
        reg [255:0] v;
        begin
            v = urnd_beat(0);
            urnd_beat7 = v & {32{8'h7F}};
        end
    endfunction

    // ------------------------------------------------------------------ vectors
    localparam integer MAXD = 200;
    reg [255:0] data_in  [0:MAXD*108-1];
    reg [255:0] data_exp [0:MAXD*3-1];
    reg [31:0]  cfg [0:31];
    integer     n_data, n_gold;
    reg [31:0]  cfg_src, cfg_dst;
    reg [7:0]   cfg_node, cfg_flags, cfg_c, cfg_cin;
    reg [3:0]   cfg_op, cfg_prof;
    reg [9:0]   cfg_h, cfg_w, cfg_inh, cfg_inw;
    string      vecdir;

    // ------------------------------------------------------------------ done-ready driver
    integer     dr_mode, dr_wait, dr_cnt;
    reg         dr_fired;
    always @(posedge clk) begin : dr_drv
        #1;
        case (dr_mode)
            0: r_done_ready = 1'b1;
            2: begin
                drs = drs ^ (drs << 13); drs = drs ^ (drs >> 17); drs = drs ^ (drs << 5);
                r_done_ready = drs[9];
            end
            3: r_done_ready = 1'b0;
            default: begin
                if (nc_done_valid === 1'b1 && !dr_fired) begin
                    if (dr_cnt >= dr_wait) begin r_done_ready = 1'b1; dr_fired = 1'b1; end
                    else begin dr_cnt = dr_cnt + 1; r_done_ready = 1'b0; end
                end else r_done_ready = 1'b0;
            end
        endcase
    end

    // ------------------------------------------------------------------ monitors
    reg     mon_en, x_en, sq_en, probe_en;
    reg     job_active, fault_seen, done_seen, pop_seen, prev_dv_wait;
    integer s_start_cyc, s_start2_cyc, s_fault_cyc, s_done_cyc, s_pop_cyc, s_last_ev, s_errbeat_cyc, s_errpres_cyc;
    integer s_wrerr_cyc, s_wqv_cyc;
    integer s_n_rq, s_n_rdb, s_n_wq, s_n_ack, s_n_pop, s_prog, idle_since, s_rqv_cyc, s_wqv_cnt;
    reg [7:0] fault_code_first;
    integer obl_q [0:63];
    integer obl_h, obl_t, obl_n;
    reg     ev_rq, ev_rdb, ev_wq, ev_ack;

    always @(posedge clk) begin : mon
        cyc = cyc + 1;
        ev_rq  = (rq_valid === 1'b1) && d_rq_ready;
        ev_rdb = d_rd_valid && (rd_ready === 1'b1);
        ev_wq  = (wq_valid === 1'b1) && d_wq_ready;
        ev_ack = d_wr_done;
        if (!rst_n) begin
            job_active = 1'b0; fault_seen = 1'b0; done_seen = 1'b0; pop_seen = 1'b0; prev_dv_wait = 1'b0;
            obl_h = 0; obl_t = 0; obl_n = 0; idle_since = cyc;
        end else if (mon_en) begin
            // ---- accepted start (a start after the completion was popped begins a new job)
            if (nc_start === 1'b1) begin
                if (!job_active || pop_seen) begin
                    job_active = 1'b1; fault_seen = 1'b0; done_seen = 1'b0; pop_seen = 1'b0; prev_dv_wait = 1'b0;
                    s_start_cyc = cyc; s_last_ev = cyc; s_fault_cyc = -1; s_done_cyc = -1; s_pop_cyc = -1;
                    s_errbeat_cyc = -1; s_errpres_cyc = -1; s_wrerr_cyc = -1; s_start2_cyc = -1; s_wqv_cyc = -1;
                    s_n_rq = 0; s_n_rdb = 0; s_n_wq = 0; s_n_ack = 0; s_n_pop = 0; s_prog = 0; s_rqv_cyc = 0; s_wqv_cnt = 0;
                    obl_h = 0; obl_t = 0; obl_n = 0;
                end else begin
                    s_start2_cyc = cyc;
                end
            end
            // ---- DDR events
            if (job_active) begin
                if (ev_rq)  s_n_rq  = s_n_rq + 1;
                if (ev_rdb) s_n_rdb = s_n_rdb + 1;
                if (ev_wq)  s_n_wq  = s_n_wq + 1;
                if (ev_ack) s_n_ack = s_n_ack + 1;
                if (ev_rq || ev_rdb || ev_wq || ev_ack) s_last_ev = cyc;
                if (ev_rdb && d_rd_error && s_errbeat_cyc < 0) s_errbeat_cyc = cyc;
                if (d_rd_valid && d_rd_error && s_errpres_cyc < 0) s_errpres_cyc = cyc;
                if (d_wr_err && s_wrerr_cyc < 0) s_wrerr_cyc = cyc;
                if (wq_valid === 1'b1 && s_wqv_cyc < 0) s_wqv_cyc = cyc;
                if (rq_valid === 1'b1) s_rqv_cyc = s_rqv_cyc + 1;
                if (wq_valid === 1'b1) s_wqv_cnt = s_wqv_cnt + 1;
                if ((ev_rdb || ev_wq) && !fault_seen) begin
                    obl_q[obl_t] = cyc; obl_t = (obl_t + 1) % 64; obl_n = obl_n + 1;
                end
            end
            // ---- progress: one pulse per transferred DDR beat (4 cycle bound), none while idle
            if (nc_progress === 1'b1) begin
                if (job_active) s_prog = s_prog + 1;
                if (obl_n > 0 && obl_q[obl_h] <= cyc) begin obl_h = (obl_h + 1) % 64; obl_n = obl_n - 1; end
            end
            if (obl_n > 0)
                `CHK(ID_PROG, cyc <= obl_q[obl_h] + 4, "no nc_progress pulse within 4 cycles of a transferred DDR beat")
            if (!job_active && (cyc - idle_since) > 3)
                `CHK(ID_PROG, nc_progress !== 1'b1, "nc_progress pulse while the executor is idle")
            if (sq_en && job_active && !fault_seen && (cyc - s_last_ev) >= 600)
                `CHK(ID_PROG, nc_progress !== 1'b1, "nc_progress pulse while the DDR is silent (synthetic/heartbeat progress)")
            // ---- busy
            if (job_active && !pop_seen && cyc >= s_start_cyc + 2)
                `CHK(ID_BUSY, nc_busy === 1'b1, "nc_busy low while a job is in progress (accepted start .. pop)")
            if (pop_seen && cyc == s_pop_cyc + 1)
                `CHK(ID_DONEHOLD, nc_done_valid === 1'b0, "nc_done_valid still high the cycle after the completion was popped")
            if (pop_seen && cyc == s_pop_cyc + 3 && !fault_seen) begin
                `CHK(ID_BUSY, nc_busy === 1'b0, "nc_busy still high 3 cycles after the completion was popped")
                job_active = 1'b0; idle_since = cyc;
            end
            // ---- completion
            if (prev_dv_wait && !(nc_fault === 1'b1))
                `CHK(ID_DONEHOLD, nc_done_valid === 1'b1, "nc_done_valid dropped before the completion was popped")
            if (nc_done_valid === 1'b1) begin
                if (!done_seen) begin
                    done_seen = 1'b1; s_done_cyc = cyc;
                    `CHK(ID_DONEACK, job_active, "nc_done_valid without an accepted start")
                    `CHK(ID_DONEACK, (s_n_ack + (ev_ack ? 1 : 0)) >= 3 && s_n_wq >= 3,
                         "nc_done_valid before all three write requests were acknowledged")
                    `CHK(ID_FLTSTK, !fault_seen, "nc_done_valid raised after a fault")
                end
                if (d_done_ready === 1'b1) begin
                    s_n_pop = s_n_pop + 1;
                    `CHK(ID_DONEHOLD, s_n_pop == 1, "second completion popped (duplicate nc_done_valid)")
                    if (!pop_seen) begin pop_seen = 1'b1; s_pop_cyc = cyc; end
                end
            end
            prev_dv_wait = (nc_done_valid === 1'b1) && !(d_done_ready === 1'b1);
            // ---- fault tracking
            if (nc_fault === 1'b1) begin
                if (!fault_seen) begin
                    fault_seen = 1'b1; s_fault_cyc = cyc; fault_code_first = nc_fault_code; obl_n = 0; obl_h = obl_t;
                end else
                    `CHK(ID_FLTSTK, nc_fault_code === fault_code_first, "nc_fault_code changed after the fault was raised")
            end else if (fault_seen)
                `CHK(ID_FLTSTK, 1'b0, "nc_fault dropped before dp reset (fault must be sticky)")
            if (fault_seen) begin
                `CHK(ID_FLTSTK, nc_busy === 1'b1, "nc_busy dropped after a fault (must stay high until dp reset)")
                if (cyc > s_fault_cyc + 4)
                    `CHK(ID_FLTSTK, !(ev_rq || ev_wq), "DDR request accepted after the fault (executor must stop issuing)")
            end
            // ---- no X on control outputs
            if (x_en) begin
                `CHK(ID_X, (^{nc_busy, nc_done_valid, nc_fault, nc_progress, rq_valid, rd_ready, wq_valid}) !== 1'bx,
                     "X/Z on a control output")
                if (nc_fault === 1'b1) `CHK(ID_X, (^nc_fault_code) !== 1'bx, "X/Z on nc_fault_code while faulted")
            end
        end
    end

    // mid-cycle probe: flip the DUT inputs and compare the outputs (combinational dependence)
    always @(posedge clk) begin : probe
        reg         v0, r0, d0;
        reg [31:0]  a0;
        reg [7:0]   b0;
        reg [321:0] w0;
        reg [375:0] all0;
        if (probe_en && rst_n && mon_en) begin
            #2;
            v0 = rq_valid; a0 = rq_addr; b0 = rq_beats;
            pf_rq = 1'b1; #1;
            `CHK(ID_REG, rq_valid === v0 && rq_addr === a0 && rq_beats === b0,
                 "rq_valid/rq_addr/rq_beats depend combinationally on rq_ready")
            pf_rq = 1'b0; #1;
            r0 = rd_ready;
            pf_rd = 1'b1; #1;
            `CHK(ID_REG, rd_ready === r0,
                 "rd_ready depends combinationally on rd_valid/rd_data/rd_last/rd_error (must be a register)")
            pf_rd = 1'b0; #1;
            w0 = {wq_valid, wq_addr, wq_data, wq_mask, wq_last};
            pf_wq = 1'b1; #1;
            `CHK(ID_REG, {wq_valid, wq_addr, wq_data, wq_mask, wq_last} === w0, "wq_* depend combinationally on wq_ready")
            pf_wq = 1'b0; #1;
            d0 = nc_done_valid;
            pf_dr = 1'b1; #1;
            `CHK(ID_REG, nc_done_valid === d0, "nc_done_valid depends combinationally on nc_done_ready")
            pf_dr = 1'b0; #1;
            all0 = {nc_busy, nc_done_valid, nc_fault, nc_fault_code, nc_progress, rq_valid, rq_addr, rq_beats, rd_ready,
                    wq_valid, wq_addr, wq_data, wq_mask, wq_last};
            pf_wr = 1'b1; #1;
            `CHK(ID_REG, {nc_busy, nc_done_valid, nc_fault, nc_fault_code, nc_progress, rq_valid, rq_addr, rq_beats, rd_ready,
                          wq_valid, wq_addr, wq_data, wq_mask, wq_last} === all0,
                 "DUT outputs depend combinationally on wr_done/wr_err")
            pf_wr = 1'b0;
        end
    end

    // ------------------------------------------------------------------ global watchdog
    always @(posedge clk) begin
        if (cyc > 60000000) begin
            $display("TB_P10_NONCONV_EXEC: global cycle limit reached");
            nerr = nerr + 1; if (first_fail_id < 0) first_fail_id = ID_JOB;
            finish_tb;
        end
    end

    // ------------------------------------------------------------------ helpers
    task tick;
        begin
            @(posedge clk);
            #1;
        end
    endtask

    task ticks;
        input integer n;
        integer i;
        begin
            for (i = 0; i < n; i = i + 1) tick;
        end
    endtask

    task rand_frame_cfg;
        integer jj;
        begin
            for (jj = 0; jj < 26; jj = jj + 1) nc_frame_cfg[32*jj +: 32] = urnd(0);
            nc_frame_cfg[839:832] = urnd(0);
        end
    endtask

    // hand-off fields change arbitrarily after nc_start / between jobs (only the start cycle matters)
    task scramble_fields;
        begin
            nc_node = urnd(0); nc_op = urnd(0); nc_profile = urnd(0); nc_c = urnd(0); nc_h = urnd(0); nc_w = urnd(0);
            nc_cin = urnd(0); nc_in_h = urnd(0); nc_in_w = urnd(0); nc_src_a_base = urnd(0); nc_dst_base = urnd(0);
            nc_flags = urnd(0); nc_src_b_base = urnd(0); nc_param_w0 = urnd(0); nc_param_w1 = urnd(0);
            nc_param_w2 = urnd(0); nc_param_w3 = urnd(0); nc_model = urnd(0); nc_frame_id = urnd(0);
            rand_frame_cfg;
        end
    endtask

    // dp reset with the mux abort (S1.3): len cycles low
    task dut_reset;
        input integer len;
        integer i;
        begin
            rst_n = 1'b0; tb_abort = 1'b1; nc_start = 1'b0;
            for (i = 0; i < len; i = i + 1) tick;
            if (len >= 2) begin
                `CHK(ID_RST, nc_busy === 1'b0 && nc_done_valid === 1'b0 && nc_fault === 1'b0 && nc_progress === 1'b0,
                     "nc_busy/nc_done_valid/nc_fault/nc_progress not idle at the end of dp reset")
                `CHK(ID_RST, rq_valid === 1'b0 && wq_valid === 1'b0, "DDR request still valid at the end of dp reset")
            end
            rst_n = 1'b1; tb_abort = 1'b0;
            dr_cnt = 0; dr_fired = 1'b0;
            tick; tick;
            `CHK(ID_RST, nc_busy === 1'b0 && nc_done_valid === 1'b0 && nc_fault === 1'b0 && rq_valid === 1'b0 &&
                 wq_valid === 1'b0, "executor not idle after dp reset release")
        end
    endtask

    // a start pulse presented while dp reset is active must be ignored (reset has priority); late = 1: start in the
    // last reset cycle
    task reset_with_start;
        input integer len;
        input integer late;
        integer i;
        begin
            drive_fields;
            rst_n = 1'b0; tb_abort = 1'b1;
            if (late == 0) begin
                nc_start = 1'b1; tick; nc_start = 1'b0;
                for (i = 1; i < len; i = i + 1) tick;
            end else begin
                for (i = 0; i < len - 1; i = i + 1) tick;
                nc_start = 1'b1; tick; nc_start = 1'b0;
            end
            rst_n = 1'b1; tb_abort = 1'b0;
            dr_cnt = 0; dr_fired = 1'b0;
            tick; tick;
            `CHK(ID_RST, nc_busy === 1'b0 && nc_done_valid === 1'b0 && nc_fault === 1'b0 && rq_valid === 1'b0 &&
                 wq_valid === 1'b0, "a nc_start presented during dp reset was not ignored")
            ticks(40);
            `CHK(ID_RST, nc_busy === 1'b0 && nc_fault === 1'b0 && rq_valid === 1'b0 && wq_valid === 1'b0,
                 "executor started although nc_start was only presented during dp reset")
        end
    endtask

    // ------------------------------------------------------------------ job description
    reg [31:0] j_win, j_src, j_dst, j_hsrc, j_hdst;     // j_h*: values driven on the hand-off
    integer    j_data, j_tmo, j_poke_pos, j_pr, j_cycmax;
    reg [7:0]  j_poke_val;
    reg [3:0]  j_op, j_pfl;
    reg [7:0]  j_node, j_flags, j_c, j_cin;
    reg [9:0]  j_h, j_w, j_inh, j_inw;
    reg        j_scr, j_idrnd, j_fast;
    integer    sbi, dbi, snap_n, mism_printed, cycles_last, lat_last;
    integer    snap_idx [0:255];
    reg [255:0] snap_val [0:255];

    task set_real;
        begin
            j_op = cfg_op; j_pfl = cfg_prof; j_node = cfg_node; j_flags = cfg_flags; j_c = cfg_c; j_h = cfg_h;
            j_w = cfg_w; j_cin = cfg_cin; j_inh = cfg_inh; j_inw = cfg_inw;
        end
    endtask

    // memory profiles
    task set_prof;
        input integer p;
        begin
            u_mem.set_ideal;
            u_mem.rs = urnd(0) | 32'd1;
            case (p)
                0: begin end                                                           // ideal
                1: begin u_mem.k_lat_min = 11; u_mem.k_lat_max = 11; u_mem.k_ack_min = 11; u_mem.k_ack_max = 11; end // S6
                2: begin u_mem.k_rq_pct = 192; u_mem.k_lat_min = 0; u_mem.k_lat_max = 16; u_mem.k_gap_pct = 64;
                         u_mem.k_wq_pct = 192; u_mem.k_ack_min = 1; u_mem.k_ack_max = 16; u_mem.k_junk = 1; end
                3: begin u_mem.k_rq_pct = 64; u_mem.k_lat_min = 0; u_mem.k_lat_max = 40; u_mem.k_gap_pct = 128;
                         u_mem.k_wq_pct = 48; u_mem.k_ack_min = 1; u_mem.k_ack_max = 60; u_mem.k_junk = 1; end
                4: begin u_mem.k_rq_pct = 256; u_mem.k_lat_min = 0; u_mem.k_lat_max = 4; u_mem.k_gap_pct = 230;
                         u_mem.k_wq_pct = 256; u_mem.k_ack_min = 1; u_mem.k_ack_max = 4; u_mem.k_junk = 1; end
                5: begin u_mem.k_rq_pct = 256; u_mem.k_lat_min = 0; u_mem.k_lat_max = 0; u_mem.k_gap_pct = 0;
                         u_mem.k_wq_pct = 32; u_mem.k_ack_min = 30; u_mem.k_ack_max = 60; u_mem.k_junk = 1; end
                6: begin u_mem.k_rq_pct = 256; u_mem.k_lat_min = 900; u_mem.k_lat_max = 900; u_mem.k_gap_pct = 0;
                         u_mem.k_wq_pct = 256; u_mem.k_ack_min = 900; u_mem.k_ack_max = 900; u_mem.k_junk = 1; end // 900-cycle waits
                7: begin u_mem.k_rq_pct = 256; u_mem.k_lat_min = 0; u_mem.k_lat_max = 0; u_mem.k_gap_pct = 0;
                         u_mem.k_slow_gap = 900; u_mem.k_slow_n = 6; u_mem.k_wq_pct = 256; u_mem.k_ack_min = 1;
                         u_mem.k_ack_max = 1; u_mem.k_junk = 1; end                    // 900-cycle gaps between beats
                default: begin end
            endcase
        end
    endtask

    // placements: window base, source and destination tensor addresses (all 32 B aligned)
    task set_place;
        input integer pl;
        reg [31:0] b, lo, hi, r1, r2;
        begin
            case (pl)
                0: begin j_src = cfg_src;                 j_dst = cfg_dst; end                  // real program addresses
                1: begin j_src = 32'h1000_0F40;           j_dst = 32'h1000_4000; end            // read straddles 4 KiB
                2: begin j_src = 32'h1000_8000;           j_dst = 32'h1000_AFE0; end            // write straddles 4 KiB
                3: begin j_src = 32'h1001_0000 - 32'h400; j_dst = 32'h1002_0000 - 32'h20; end   // 64 KiB / 128 KiB carries
                4: begin j_src = 32'h0FFF_FF00;           j_dst = 32'h1000_2000; end            // crosses 0x1000_0000
                5: begin j_src = 32'h7FFF_FD00;           j_dst = 32'h8000_3000; end            // crosses 2 GiB (bit 31)
                6: begin j_src = 32'hFFE0_0100;           j_dst = 32'hFFE0_8000; end            // top of the address space
                7: begin j_src = 32'h0000_2000;           j_dst = 32'h0000_4000; end            // bottom of the address space
                8: begin j_src = 32'h1010_0000;           j_dst = 32'h1010_0000 + 32'd3456; end // dst directly after src
                9: begin j_src = 32'h1021_0000;           j_dst = 32'h1021_0000 - 32'd96; end   // dst directly before src
                10: begin j_src = 32'h1030_0000;          j_dst = 32'h1030_0E00; end            // same 4 KiB page
                11: begin j_src = 32'h3FFF_F000 - 32'h40; j_dst = 32'h4000_1000; end            // crosses bit 30
                12: begin j_src = 32'hC000_0F20;          j_dst = 32'hC000_6FC0; end            // bits 31 and 30 set
                default: begin
                    b  = urnd(0) & 32'hFFF0_0000;
                    r1 = (urnd(0) & 32'h0003_FFE0) + 32'h0000_2000;
                    r2 = (urnd(0) & 32'h0003_FFE0) + 32'h0008_0000;
                    if (urnd(0) & 1) begin j_src = b + r1; j_dst = b + r2; end
                    else begin j_src = b + r2; j_dst = b + r1; end
                end
            endcase
            j_hsrc = j_src; j_hdst = j_dst;
            lo = (j_src < j_dst) ? j_src : j_dst;
            j_win = (lo - 32'h2000) & 32'hFFFF_FFE0;
            hi = (j_src < j_dst) ? j_dst : j_src;
            if ((hi - j_win) > 32'h000D_0000) setup_fail("placement does not fit the memory window");
        end
    endtask

    function in_dst_beat;
        input integer idx;
        begin in_dst_beat = (idx >= dbi && idx < dbi + 3); end
    endfunction
    function in_src_beat;
        input integer idx;
        begin in_src_beat = (idx >= sbi && idx < sbi + 108); end
    endfunction

    task push_snap;
        input integer idx;
        begin
            if (!in_dst_beat(idx) && snap_n < 256) begin
                snap_idx[snap_n] = idx; snap_val[snap_n] = u_mem.mem[idx]; snap_n = snap_n + 1;
            end
        end
    endtask

    task prep_mem;
        integer b;
        reg [255:0] t;
        begin
            u_mem.win_base = j_win;
            sbi = (j_src - j_win) >> 5;
            dbi = (j_dst - j_win) >> 5;
            for (b = -8; b < 108 + 8; b = b + 1) begin
                if (b >= 0 && b < 108) u_mem.mem[sbi + b] = data_in[j_data * 108 + b];
                else if (!in_dst_beat(sbi + b)) u_mem.mem[sbi + b] = urnd_beat7(0);
            end
            for (b = -8; b < 3 + 8; b = b + 1) begin
                if (b >= 0 && b < 3) u_mem.mem[dbi + b] = ~data_exp[j_data * 3 + b];
                else if (!in_src_beat(dbi + b)) u_mem.mem[dbi + b] = urnd_beat(0);
            end
            if (j_poke_pos >= 0) begin
                t = u_mem.mem[sbi + (j_poke_pos >> 5)];
                t[8 * (j_poke_pos & 31) +: 8] = j_poke_val;
                u_mem.mem[sbi + (j_poke_pos >> 5)] = t;
            end
            snap_n = 0;
            for (b = -8; b < 108 + 8; b = b + 1) push_snap(sbi + b);
            for (b = -8; b < 3 + 8; b = b + 1) push_snap(dbi + b);
            u_mem.exp_rd_base = j_src; u_mem.exp_rd_nbeats = 108;
            u_mem.exp_wr_base = j_dst; u_mem.exp_wr_nbytes = 96;
            u_mem.chk_en = 1'b1;
            u_mem.clr_job;
        end
    endtask

    task drive_fields;
        begin
            nc_node = j_idrnd ? urnd(0) : j_node;
            nc_op = j_op; nc_profile = j_pfl; nc_c = j_c; nc_h = j_h; nc_w = j_w; nc_cin = j_cin; nc_in_h = j_inh;
            nc_in_w = j_inw; nc_src_a_base = j_hsrc; nc_dst_base = j_hdst; nc_flags = j_idrnd ? urnd(0) : j_flags;
            nc_src_b_base = urnd(0); nc_param_w0 = urnd(0); nc_param_w1 = urnd(0); nc_param_w2 = urnd(0);
            nc_param_w3 = urnd(0); nc_model = urnd(0); nc_frame_id = urnd(0);
            rand_frame_cfg;
        end
    endtask

    // wait until the DUT is idle (busy low) - bounded
    task wait_idle;
        integer w;
        begin
            w = 0;
            while ((nc_busy !== 1'b0 || nc_done_valid !== 1'b0) && w < 300) begin tick; w = w + 1; end
            `CHK(ID_IDLE, nc_busy === 1'b0 && nc_done_valid === 1'b0 && nc_fault === 1'b0,
                 "executor not idle before nc_start (busy/done/fault)")
        end
    endtask

    task do_start;
        begin
            drive_fields;
            nc_start = 1'b1;
            tick;
            nc_start = 1'b0;
            if (j_scr) scramble_fields;
        end
    endtask

    // ------------------------------------------------------------------ result / coverage checks
    function integer chan_sum;
        input integer d;
        input integer ch;
        integer i, idx, s;
        reg [255:0] w;
        begin
            s = 0;
            for (i = 0; i < 36; i = i + 1) begin
                idx = 36 * ch + i;
                w = data_in[d * 108 + (idx >> 5)];
                s = s + w[8 * (idx & 31) +: 8];
            end
            chan_sum = s;
        end
    endfunction

    task check_result;
        input integer stage;
        integer b, k, ch;
        reg [255:0] g, e;
        reg ok;
        begin
            for (b = 0; b < 3; b = b + 1) begin
                g = u_mem.mem[dbi + b];
                e = data_exp[j_data * 3 + b];
                ok = (g === e);
                `CHK(ID_ARITH, ok, "result beat in DDR differs from the reference (floor((sum+18)/36))")
                if (j_data < n_gold) `CHK(ID_GOLD, ok, "result beat in DDR differs from the golden node 58 output")
                if (!ok && stage == 0 && mism_printed < 12) begin
                    for (k = 0; k < 32; k = k + 1) begin
                        if (g[8*k +: 8] !== e[8*k +: 8] && mism_printed < 12) begin
                            ch = 32 * b + k;
                            mism_printed = mism_printed + 1;
                            $display("TB_P10_NONCONV_EXEC: MISMATCH job=%0d data=%0d channel=%0d got=0x%02h exp=0x%02h (channel sum %0d)",
                                     job_no, j_data, ch, g[8*k +: 8], e[8*k +: 8], chan_sum(j_data, ch));
                        end
                    end
                end
            end
        end
    endtask

    task check_neighbours;
        integer i, bad;
        begin
            bad = 0;
            for (i = 0; i < snap_n; i = i + 1)
                if (u_mem.mem[snap_idx[i]] !== snap_val[i]) bad = bad + 1;
            `CHK(ID_WRCOV, bad == 0, "memory outside the result window (source tensor / neighbours) was modified")
        end
    endtask

    task check_model;
        input integer complete;
        integer b, bad_r, bad_w;
        begin
            `CHK(ID_RDREQ, u_mem.err_rdreq == 0, "read request violates the format (1..16 beats, 32 B aligned)")
            `CHK(ID_RDCOV, u_mem.err_rdcov == 0, "read beat outside the expected 3456 B tensor or requested twice")
            `CHK(ID_WRREQ, u_mem.err_wrreq == 0, "write beat violates alignment / framing / consecutive / <=16 beats")
            `CHK(ID_WRCOV, u_mem.err_wrcov == 0, "result byte outside the 96 B window or written twice")
            `CHK(ID_WRCOV, u_mem.err_win == 0, "access outside the memory window")
            `CHK(ID_STAB, u_mem.err_stab == 0, "valid/payload not stable until accepted (rq_* / wq_*)")
            `CHK(ID_X, u_mem.err_x == 0, "X on a DDR requester valid/payload")
            if (complete) begin
                bad_r = 0; bad_w = 0;
                for (b = 0; b < 108; b = b + 1) if (u_mem.rcov[b] != 1) bad_r = bad_r + 1;
                for (b = 0; b < 96; b = b + 1) if (u_mem.wcov[b] != 1) bad_w = bad_w + 1;
                `CHK(ID_RDCOV, bad_r == 0, "not every tensor beat was read exactly once")
                `CHK(ID_RDCOV, u_mem.n_rd_beats == 108 && u_mem.n_rq_beats == 108,
                     "read beat count differs from 108 (S6.2)")
                `CHK(ID_WRCOV, bad_w == 0, "not every result byte was written exactly once")
                `CHK(ID_WRCOV, u_mem.n_wq_beats == 3 && u_mem.n_acks == 3, "write beat/ack count differs from 3 (S6.2)")
                `CHK(ID_RDREQ, u_mem.max_rd_out <= 16, "more than 16 outstanding read requests")
            end
        end
    endtask

    // ------------------------------------------------------------------ positive job
    task drive_idle_fields;
        begin
            scramble_fields;
        end
    endtask

    task run_pos;
        integer n;
        begin
            mism_printed = 0;
            prep_mem;
            sq_en = 1'b0;
            wait_idle;
            dr_cnt = 0; dr_fired = 1'b0;
            do_start;
            n = 0;
            while (!done_seen && !fault_seen && n < j_tmo) begin tick; n = n + 1; end
            if (fault_seen) begin
                $display("TB_P10_NONCONV_EXEC: unexpected fault code 0x%02h at cycle %0d (start %0d) job=%0d data=%0d",
                         fault_code_first, s_fault_cyc, s_start_cyc, job_no, j_data);
                `CHK(ID_NOFLT, 1'b0, "unexpected nc_fault during a legal MEAN36 job")
                ticks(10);
                dut_reset(8);
            end else if (!done_seen) begin
                `CHK(ID_JOB, 1'b0, "job timeout: neither nc_done_valid nor nc_fault")
                dut_reset(8);
            end else begin
                check_result(0);
                n = 0;
                while (!pop_seen && n < j_tmo) begin tick; n = n + 1; end
                `CHK(ID_DONEHOLD, pop_seen, "completion never popped")
                if (!j_fast) ticks(8);
                check_result(1);
                check_neighbours;
                check_model(1);
                cycles_last = s_done_cyc - s_start_cyc;
                if (job_no == 1)
                    $display("TB_P10_NONCONV_EXEC: INFO power-up job: %0d read requests (%0d beats, max %0d outstanding), %0d write beats in %0d requests",
                             u_mem.n_rq, u_mem.n_rq_beats, u_mem.max_rd_out, u_mem.n_wq_beats, u_mem.n_wq_req);
                `CHK(ID_CYC, cycles_last >= 112, "nc_start -> nc_done_valid shorter than the 108 read beats allow")
                if (j_cycmax > 0)
                    `CHK(ID_CYC, cycles_last <= j_cycmax, "nc_start -> nc_done_valid exceeds the S6/S7.4 estimate")
                `CHK(ID_NOFLT, nc_fault === 1'b0, "nc_fault raised after a good job")
                if (!j_fast)
                    `CHK(ID_IDLE, nc_busy === 1'b0 && nc_done_valid === 1'b0,
                         "executor not idle after the completion was popped")
                `CHK(ID_DONEHOLD, s_n_pop == 1, "completion popped other than exactly once")
            end
            drive_idle_fields;
        end
    endtask

    task job_pos;
        input integer d;
        input integer pl;
        input integer pr;
        input integer dm;
        input integer dw;
        input integer scr;
        input integer probe;
        begin
            job_no = job_no + 1;
            j_data = d; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0;
            set_place(pl); set_prof(pr); set_real;
            j_pr = pr;
            dr_mode = dm; dr_wait = dw; dr_cnt = 0; dr_fired = 1'b0;
            j_scr = (scr != 0); probe_en = (probe != 0);
            j_idrnd = ((job_no % 3) == 0);
            j_tmo = (pr == 6) ? 60000 : (pr == 7) ? 30000 : 12000;
            run_pos;
            probe_en = 1'b0;
        end
    endtask

    // ------------------------------------------------------------------ negative job (fault expected)
    // ref_kind: 0 nc_start, 1 accepted error beat (fault must not precede the presented error beat), 2 write error,
    // 3 injection time of the memory model, 4 last DDR event
    task run_neg;
        input integer exp_code;
        input integer cls_id;
        input integer ref_kind;
        input integer lat_min;
        input integer lat_max;
        input integer expect_noddr;
        integer n, ref_cyc;
        begin
            mism_printed = 0;
            prep_mem;
            sq_en = 1'b0;
            wait_idle;
            dr_cnt = 0; dr_fired = 1'b0;
            do_start;
            n = 0;
            while (!fault_seen && !done_seen && n < j_tmo) begin tick; n = n + 1; end
            if (done_seen) begin
                `CHK(cls_id, 1'b0, "completion raised instead of the expected fault")
            end else if (!fault_seen) begin
                `CHK(cls_id, 1'b0, "no nc_fault within the time limit")
            end else begin
                if (fault_code_first !== exp_code[7:0])
                    $display("TB_P10_NONCONV_EXEC: fault code 0x%02h, expected 0x%02h (job=%0d data=%0d class=%0s)",
                             fault_code_first, exp_code[7:0], job_no, j_data, idname(cls_id));
                `CHK(cls_id, fault_code_first === exp_code[7:0], "wrong nc_fault_code")
                case (ref_kind)
                    0: ref_cyc = s_start_cyc;
                    1: ref_cyc = s_errbeat_cyc;
                    2: ref_cyc = s_wrerr_cyc;
                    3: ref_cyc = u_mem.viol_cyc;
                    default: ref_cyc = s_last_ev;
                endcase
                lat_last = s_fault_cyc - ref_cyc;
                `CHK(cls_id, ref_cyc > 0, "fault reference event never happened")
                `CHK(cls_id, lat_last >= lat_min && lat_last <= lat_max, "fault latency outside the allowed window")
                if (!(lat_last >= lat_min && lat_last <= lat_max))
                    $display("TB_P10_NONCONV_EXEC: fault latency %0d outside [%0d,%0d] (job=%0d class=%0s)", lat_last,
                             lat_min, lat_max, job_no, idname(cls_id));
                if (ref_kind == 1)
                    `CHK(cls_id, s_fault_cyc >= s_errpres_cyc, "fault before the error beat was presented")
                if (expect_noddr)
                    `CHK(cls_id, s_n_rq == 0 && s_n_wq == 0 && s_n_rdb == 0 && s_rqv_cyc == 0 && s_wqv_cnt == 0,
                         "DDR traffic issued (or requested) although the job is invalid")
                ticks(60);
                `CHK(ID_FLTSTK, nc_fault === 1'b1 && nc_busy === 1'b1 && nc_done_valid !== 1'b1,
                     "fault/busy/done state changed 60 cycles after the fault")
                `CHK(ID_FLTSTK, !done_seen, "completion after a fault")
            end
            dut_reset(8);
            drive_idle_fields;
        end
    endtask

    // wr_err one cycle AFTER the done pulse of the last write request (interface note: also reported): the completion
    // may already be pending when the fault arrives; a fault 0x07 must follow within 4 cycles of the error pulse
    task run_lateerr;
        integer n;
        begin
            mism_printed = 0;
            prep_mem; sq_en = 1'b0; wait_idle; dr_cnt = 0; dr_fired = 1'b0;
            do_start;
            n = 0;
            while (!fault_seen && !done_seen && n < j_tmo) begin tick; n = n + 1; end
            n = 0;
            while (!fault_seen && n < 12) begin tick; n = n + 1; end
            `CHK(ID_FLTWR, fault_seen, "wr_err one cycle after the last write completion was not reported")
            $display("TB_P10_NONCONV_EXEC: INFO late wr_err: err pulse cyc %0d, done_valid cyc %0d, pop cyc %0d, fault cyc %0d code 0x%02h",
                     s_wrerr_cyc, s_done_cyc, s_pop_cyc, s_fault_cyc, fault_code_first);
            if (fault_seen) begin
                `CHK(ID_FLTWR, fault_code_first === 8'h07, "late wr_err: fault code is not 0x07")
                if (fault_code_first !== 8'h07)
                    $display("TB_P10_NONCONV_EXEC: late wr_err: fault code 0x%02h", fault_code_first);
                lat_last = s_fault_cyc - s_wrerr_cyc;
                `CHK(ID_FLTWR, lat_last >= -64 && lat_last <= 4, "late wr_err: fault later than 4 cycles after the error pulse")
                ticks(30);
                `CHK(ID_FLTSTK, nc_fault === 1'b1 && nc_busy === 1'b1, "state changed after the late wr_err fault")
            end
            dut_reset(8);
            drive_idle_fields;
        end
    endtask

    // stray read beat after all beats were read (beat without outstanding request)
    task run_stray;
        integer n;
        begin
            mism_printed = 0;
            prep_mem; sq_en = 1'b0; wait_idle; dr_cnt = 0; dr_fired = 1'b0;
            do_start;
            n = 0;
            while (!fault_seen && !done_seen && n < j_tmo) begin tick; n = n + 1; end
            `CHK(ID_JOB, u_mem.viol_fired == 1, "stray beat injection never fired (test setup)")
            if (fault_seen) begin
                `CHK(ID_FLTINT, fault_code_first === 8'h0B, "stray read beat: fault code is not 0x0B")
                if (fault_code_first !== 8'h0B)
                    $display("TB_P10_NONCONV_EXEC: stray beat: fault code 0x%02h", fault_code_first);
                `CHK(ID_FLTINT, u_mem.n_stray_acc <= 1, "stray beat accepted more than once")
                ticks(30);
            end else if (done_seen) begin
                // the executor completed without ever accepting the stray beat (rd_ready low): nothing to check
                if (u_mem.n_stray_acc > 0)
                    `CHK(ID_FLTINT, 1'b0, "stray read beat accepted without any fault (executor completed normally)")
                else
                    $display("TB_P10_NONCONV_EXEC: INFO stray beat not applicable (rd_ready was low), job %0d", job_no);
            end else
                `CHK(ID_JOB, 1'b0, "stray beat job: neither fault nor completion")
            dut_reset(8);
            drive_idle_fields;
        end
    endtask

    // nc_start while busy: pulse 'when' cycles after the first start (when < 0: with the completion pending)
    integer sb_applied;
    task run_startbusy;
        input integer when;
        integer n;
        begin
            mism_printed = 0;
            prep_mem; sq_en = 1'b0; wait_idle; dr_cnt = 0; dr_fired = 1'b0;
            do_start;
            n = 0;
            if (when >= 0) begin
                while (n < when && !fault_seen && !done_seen) begin tick; n = n + 1; end
            end else begin
                while (!done_seen && !fault_seen && n < j_tmo) begin tick; n = n + 1; end
            end
            if (fault_seen || (when >= 0 && done_seen)) begin
                $display("TB_P10_NONCONV_EXEC: INFO start-while-busy at %0d not applicable (job ended: fault=%0d done=%0d)",
                         when, fault_seen, done_seen);
            end else begin
                sb_applied = sb_applied + 1;
                drive_fields;
                nc_start = 1'b1;
                tick;
                nc_start = 1'b0;
                n = 0;
                while (!fault_seen && n < 40) begin tick; n = n + 1; end
                `CHK(ID_FLTINT, fault_seen, "nc_start while busy did not raise a fault")
                if (fault_seen) begin
                    `CHK(ID_FLTINT, fault_code_first === 8'h0B, "nc_start while busy: fault code is not 0x0B")
                    if (fault_code_first !== 8'h0B)
                        $display("TB_P10_NONCONV_EXEC: start-while-busy at %0d: fault code 0x%02h", when, fault_code_first);
                    ticks(20);
                    `CHK(ID_FLTSTK, nc_fault === 1'b1 && nc_busy === 1'b1,
                         "state changed after the start-while-busy fault")
                end
            end
            dut_reset(8);
            drive_idle_fields;
        end
    endtask

    // ------------------------------------------------------------------ stall test (G5 / G6)
    // kind: 0 request stall, 1 read data stall from the start, 2 read data dries up after 1 beat, 3 write acceptance
    // stall, 4 write ack stall, 5 read data dries up after 106 beats.  release_after < 0: never released (time-out expected)
    task run_stall;
        input integer kind;
        input integer release_after;
        input integer pr;
        input integer abort_mode;
        integer t, ref_cyc;
        begin
            mism_printed = 0;
            set_prof(pr);
            u_mem.k_junk = 1'b1;
            prep_mem; wait_idle; dr_cnt = 0; dr_fired = 1'b0;
            abort_on_fault = (abort_mode != 0);
            case (kind)
                0: u_mem.k_rq_hold = 1'b1;
                1: u_mem.k_rd_hold = 1'b1;
                3: u_mem.k_wq_hold = 1'b1;
                4: u_mem.k_ack_hold = 1'b1;
                default: begin end
            endcase
            sq_en = 1'b1;
            do_start;
            if (kind == 2 || kind == 5) begin
                t = 0;
                while (u_mem.n_rd_beats < ((kind == 2) ? 1 : 106) && t < 3000) begin tick; t = t + 1; end
                u_mem.k_rd_hold = 1'b1;
            end
            if (kind == 3) begin
                t = 0;
                while (wq_valid !== 1'b1 && t < 3000 && !fault_seen) begin tick; t = t + 1; end
            end
            if (kind == 4) begin
                t = 0;
                while (u_mem.n_wq_beats < 3 && t < 3000 && !fault_seen) begin tick; t = t + 1; end
            end
            if (release_after >= 0) begin
                // legal wait below DMA_TIMEOUT: hold for release_after cycles, release, the job must finish cleanly
                ticks(release_after);
                u_mem.k_rq_hold = 1'b0; u_mem.k_rd_hold = 1'b0; u_mem.k_wq_hold = 1'b0; u_mem.k_ack_hold = 1'b0;
                sq_en = 1'b0;
                t = 0;
                while (!done_seen && !fault_seen && t < 20000) begin tick; t = t + 1; end
                `CHK(ID_FLTTO, !fault_seen, "executor faulted during a wait shorter than DMA_TIMEOUT")
                `CHK(ID_JOB, done_seen, "executor did not complete after a legal DDR stall")
                if (done_seen && !fault_seen) begin
                    t = 0; while (!pop_seen && t < 200) begin tick; t = t + 1; end
                    ticks(8);
                    check_result(0); check_neighbours; check_model(1);
                end else dut_reset(8);
            end else begin
                t = 0;
                while (!fault_seen && !done_seen && t < 4000) begin tick; t = t + 1; end
                if (!fault_seen) begin
                    `CHK(ID_FLTTO, 1'b0, "no nc_fault although the DDR stalled for far more than DMA_TIMEOUT")
                end else begin
                    `CHK(ID_FLTTO, fault_code_first === 8'h07, "time-out fault code is not 0x07")
                    ref_cyc = (kind == 3) ? s_wqv_cyc : s_last_ev;
                    lat_last = s_fault_cyc - ref_cyc;
                    $display("TB_P10_NONCONV_EXEC: INFO stall kind %0d: fault 0x%02h %0d cycles after the reference event",
                             kind, fault_code_first, lat_last);
                    `CHK(ID_FLTTO, lat_last >= 1004 && lat_last <= 1048,
                         "time-out fault outside [1004,1048] cycles after the last DDR event")
                    ticks(40);
                    `CHK(ID_FLTSTK, nc_fault === 1'b1 && nc_busy === 1'b1 && nc_done_valid !== 1'b1,
                         "state changed after the time-out fault")
                end
                sq_en = 1'b0;
                dut_reset(8);
            end
            u_mem.set_ideal; abort_on_fault = 1'b1; sq_en = 1'b0;
            drive_idle_fields;
        end
    endtask

    // ------------------------------------------------------------------ main
    integer i, k, d, pl, pr, v, f, t, nb;
    integer cyc_ideal = 0, cyc_s6 = 0;
    reg [9:0] bad10;
    reg [7:0] bad8;

    task group_golden;
        integer pr2, d2;
        begin
            // power-up first job: ideal memory, pop at once, no scrambling (X check on the data registers)
            job_pos(0, 0, 0, 0, 0, 0, 0);
            cyc_ideal = cycles_last;
            $display("TB_P10_NONCONV_EXEC: INFO ideal memory: nc_start -> nc_done_valid = %0d cycles", cyc_ideal);
            for (pr2 = 0; pr2 < 8; pr2 = pr2 + 1) begin
                for (d2 = 0; d2 < 2; d2 = d2 + 1) begin
                    if (d2 < n_gold || n_gold == 0) begin
                        job_pos(d2, 0, pr2, (pr2 + d2) % 3, 3 * pr2, (pr2 + d2) & 1, (pr2 == 2 || pr2 == 3));
                        if (pr2 == 1 && d2 == 0) begin
                            cyc_s6 = cycles_last;
                            $display("TB_P10_NONCONV_EXEC: INFO S6 memory (latency 12, ack 12): nc_start -> nc_done_valid = %0d cycles",
                                     cyc_s6);
                        end
                    end
                end
            end
            // S6 cycle bound on the golden data (S7.4 estimate 404 incl. the 100-cycle allowance)
            for (d2 = 0; d2 < 2; d2 = d2 + 1) begin
                job_no = job_no + 1;
                j_data = d2; j_poke_pos = -1; set_place(0); set_prof(1); set_real; dr_mode = 0; dr_wait = 0;
                j_scr = 0; j_idrnd = 0; probe_en = 0; j_tmo = 5000; j_cycmax = 404; j_fast = 1'b0;
                run_pos;
            end
            j_cycmax = 0;
        end
    endtask

    task group_datasets;
        integer d2;
        begin
            for (d2 = 0; d2 < n_data; d2 = d2 + 1)
                if (!quick || (d2 % 3) == 0 || d2 < 8)
                    job_pos(d2, (d2 % 13), (d2 % 6), (d2 % 3), (d2 % 5), (d2 & 1), ((d2 % 5) == 0));
        end
    endtask

    task group_places;
        integer pl2, pr2, k2, d2;
        begin
            for (pl2 = 0; pl2 <= 12; pl2 = pl2 + 1)
                for (pr2 = 0; pr2 < 6; pr2 = pr2 + 2)
                    job_pos(pl2 & 1, pl2, pr2 + (pl2 % 2), pl2 % 3, pl2, pl2 & 1, 1);
            for (k2 = 0; k2 < (quick ? 20 : 60); k2 = k2 + 1) begin
                d2 = urnd(0) % n_data;
                job_pos(d2, 100 + k2, urnd(0) % 6, urnd(0) % 3, urnd(0) % 40, urnd(0) & 1, (k2 % 4) == 0);
            end
        end
    endtask

    task group_fastb2b;           // start in the first cycle after nc_busy fell (back-to-back jobs)
        integer k2;
        begin
            for (k2 = 0; k2 < (quick ? 6 : 24); k2 = k2 + 1) begin
                job_no = job_no + 1;
                j_data = (k2 * 5) % n_data; j_poke_pos = -1; j_cycmax = 0; set_place(k2 % 5); set_prof(k2 % 3); set_real;
                dr_mode = (k2 % 2) ? 0 : 1; dr_wait = 0; j_scr = (k2 & 1); j_idrnd = 0; probe_en = 0; j_tmo = 6000;
                j_fast = 1'b1;
                run_pos;
            end
            j_fast = 1'b0;
        end
    endtask

    task group_hold;              // pop delayed far beyond any DMA time-out
        integer k2;
        begin
            for (k2 = 0; k2 < 3; k2 = k2 + 1) begin
                job_no = job_no + 1;
                j_data = k2; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2); set_prof(k2); set_real;
                dr_mode = 1; dr_wait = (k2 == 0) ? 3000 : (k2 == 1) ? 1500 : 40; j_scr = 1; j_idrnd = 0;
                probe_en = (k2 == 0); j_tmo = 12000;
                run_pos;
                probe_en = 1'b0;
            end
        end
    endtask

    task group_slow;              // legal waits below DMA_TIMEOUT
        begin
            job_pos(0, 0, 6, 1, 0, 1, 0);     // every read/write/ack latency 900
            job_pos(1, 1, 7, 1, 5, 0, 0);     // 900-cycle gaps between the first six beats
            job_no = job_no + 1; j_data = 0; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(0); set_real;
            dr_mode = 0; j_scr = 0; j_idrnd = 0; probe_en = 0; j_tmo = 20000;
            run_stall(0, 1015, 0, 1);         // request acceptance stalled for 1015 cycles after the start
            job_no = job_no + 1; j_data = 1; set_place(1);
            run_stall(3, 1015, 0, 1);         // write acceptance stalled for 1015 cycles
            job_no = job_no + 1; j_data = 0; set_place(2);
            run_stall(4, 1015, 2, 1);         // write acks withheld for 1015 cycles
            job_no = job_no + 1; j_data = 1; set_place(3);
            run_stall(2, 1015, 0, 1);         // read data withheld for 1015 cycles after the first beat
            job_no = job_no + 1; j_data = 0; set_place(4);
            run_stall(5, 1015, 0, 1);         // read data withheld for 1015 cycles after beat 106
        end
    endtask

    task group_timeouts;
        integer k2;
        begin
            for (k2 = 0; k2 < (quick ? 6 : 12); k2 = k2 + 1) begin
                job_no = job_no + 1;
                j_data = k2 & 1; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2); set_real;
                dr_mode = 3; j_scr = (k2 & 1); j_idrnd = 0; probe_en = 0;
                run_stall(k2 % 6, -1, (k2 / 6) ? 2 : 0, ((k2 & 1) == 0));
            end
        end
    endtask

    task group_rderr;
        integer k2;
        begin
            for (k2 = 0; k2 < (quick ? 8 : 28); k2 = k2 + 1) begin
                job_no = job_no + 1;
                j_data = k2 % n_data; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2 % 8); set_prof(k2 % 6); set_real;
                u_mem.k_err_req = k2 % 7; u_mem.k_err_mode = (k2 / 7) % 4; u_mem.k_junk = 1'b1;
                u_mem.k_err_garbage = ((k2 % 2) == 1);     // a failing request returns garbage (bit 7 set): still 0x07
                dr_mode = 3; j_scr = (k2 & 1); j_idrnd = 0; probe_en = 0; j_tmo = 3000; abort_on_fault = ((k2 % 3) != 0);
                run_neg(8'h07, ID_FLTRD, 1, -64, 4, 0);
                u_mem.set_ideal; abort_on_fault = 1'b1;
            end
        end
    endtask

    task group_wrerr;
        integer k2;
        begin
            for (k2 = 0; k2 < 6; k2 = k2 + 1) begin
                job_no = job_no + 1;
                j_data = k2 % n_data; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2); set_prof(k2 % 4); set_real;
                u_mem.k_wrerr_req = k2 % 3; u_mem.k_wrerr_mode = k2 / 3; u_mem.k_ack_min = 3; u_mem.k_ack_max = 9;
                dr_mode = 3; j_scr = (k2 & 1); j_idrnd = 0; probe_en = 0; j_tmo = 3000; abort_on_fault = ((k2 & 1) == 0);
                run_neg(8'h07, ID_FLTWR, 2, -64, 4, 0);
                u_mem.set_ideal; abort_on_fault = 1'b1;
            end
            for (k2 = 0; k2 < 4; k2 = k2 + 1) begin                      // error one cycle after the last completion
                job_no = job_no + 1;
                j_data = k2; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2); set_prof(k2); set_real;
                u_mem.k_wrerr_req = 2; u_mem.k_wrerr_mode = 2; u_mem.k_ack_min = 1 + 4 * k2; u_mem.k_ack_max = 3 + 6 * k2;
                dr_mode = (k2 & 1) ? 0 : 3; j_scr = (k2 & 1); j_idrnd = 0; probe_en = 0; j_tmo = 3000;
                abort_on_fault = (k2 < 2);
                run_lateerr;
                u_mem.set_ideal; abort_on_fault = 1'b1;
            end
        end
    endtask

    task group_negbyte;
        integer k2, pos;
        begin
            for (k2 = 0; k2 < (negall ? 3456 : (quick ? 60 : 340)); k2 = k2 + 1) begin
                job_no = job_no + 1;
                if (negall) pos = k2;
                else if (k2 < 108) pos = 32 * k2 + ((k2 * 7) & 31);                         // one byte in every beat
                else if (k2 < 108 + 96) pos = 36 * (k2 - 108) + (((k2 & 1) == 0) ? 0 : 35); // first / last byte of channels
                else if (k2 < 108 + 96 + 36) pos = 36 * ((k2 * 5) % 96) + (k2 - 204);       // every in-channel offset
                else pos = urnd(0) % 3456;
                if (k2 == 0) pos = 0;
                if (k2 == 1) pos = 3455;
                j_data = (k2 * 3) % n_data; j_poke_pos = pos;
                j_poke_val = (k2 % 4 == 0) ? 8'h80 : (k2 % 4 == 1) ? 8'hFF : (k2 % 4 == 2) ? 8'hA5 : (8'h80 + (k2 % 128));
                j_cycmax = 0; j_fast = 1'b0; set_place(k2 % 8); set_prof(k2 % 3); set_real;
                dr_mode = 3; j_scr = (k2 & 1); j_idrnd = 0; probe_en = 0; j_tmo = 2500; abort_on_fault = ((k2 % 5) != 0);
                run_neg(8'h09, ID_FLTNEG, 4, 0, 100000, 0);
                u_mem.set_ideal; abort_on_fault = 1'b1; j_poke_pos = -1;
            end
        end
    endtask

    task group_opprof;
        integer vv;
        begin
            for (vv = 0; vv < 256; vv = vv + 1) begin
                if ((!quick || (vv % 4) == 0 || vv == 6 || vv == 10) &&
                    vv != ((cfg_op << 4) | cfg_prof) &&
                    vv != 8'h14 && vv != 8'h47 && vv != 8'h36) begin
                    job_no = job_no + 1;
                    j_data = vv % n_data; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(vv % 5); set_prof(0); set_real;
                    j_op = vv[7:4]; j_pfl = vv[3:0];
                    dr_mode = 3; j_scr = (vv & 1); j_idrnd = 0; probe_en = 0; j_tmo = 400; abort_on_fault = 1'b1;
                    run_neg(8'h02, ID_FLTOP, 0, 0, 4, 1);
                end
            end
        end
    endtask

    task group_geom;
        integer ff, kk, nbits;
        reg [9:0] cv, bv;
        begin
            for (ff = 0; ff < 8; ff = ff + 1) begin
                nbits = (ff < 2) ? 8 : (ff < 6) ? 10 : 5;
                for (kk = 0; kk < nbits + 3; kk = kk + 1) begin
                    if (!quick || kk >= nbits || (kk % 3) == 0) begin
                        job_no = job_no + 1;
                        j_data = (ff * 13 + kk) % n_data; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0;
                        set_place(ff % 4); set_prof(0); set_real;
                        case (ff)
                            0: cv = cfg_c;   1: cv = cfg_cin; 2: cv = cfg_h; 3: cv = cfg_w; 4: cv = cfg_inh; 5: cv = cfg_inw;
                            default: cv = 10'd0;
                        endcase
                        if (ff < 6) begin
                            if (kk < nbits) bv = cv ^ (10'd1 << kk);                 // single-bit flip of the field
                            else if (kk == nbits) bv = cv + 10'd1;
                            else if (kk == nbits + 1) bv = cv - 10'd1;
                            else bv = 10'd0;
                            case (ff)
                                0: j_c = bv[7:0];  1: j_cin = bv[7:0];  2: j_h = bv;  3: j_w = bv;  4: j_inh = bv;  default: j_inw = bv;
                            endcase
                        end else begin
                            // misaligned base address: flip / set low address bits (ff 6 = src, 7 = dst)
                            bv = (kk < 5) ? (10'd1 << kk) : (kk == 5) ? 10'd31 : (kk == 6) ? 10'd17 : 10'd3;
                            if (ff == 6) j_hsrc = j_src + {22'd0, bv}; else j_hdst = j_dst + {22'd0, bv};
                        end
                        dr_mode = 3; j_scr = (kk & 1); j_idrnd = 0; probe_en = 0; j_tmo = 400; abort_on_fault = 1'b1;
                        run_neg(8'h02, ID_FLTGEO, 0, 0, 4, 1);
                    end
                end
            end
        end
    endtask

    task group_violations;
        integer k2;
        begin
            for (k2 = 0; k2 < 7; k2 = k2 + 1) begin                      // rd_last one beat early on each request
                job_no = job_no + 1;
                j_data = k2; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2); set_prof(k2 % 3); set_real;
                u_mem.k_viol = 1; u_mem.k_viol_arg = k2;
                dr_mode = 3; j_scr = 0; j_idrnd = 0; probe_en = 0; j_tmo = 3000; abort_on_fault = ((k2 & 1) == 0);
                run_neg(8'h0B, ID_FLTINT, 3, 0, 150, 0);
                u_mem.set_ideal; abort_on_fault = 1'b1;
            end
            for (k2 = 0; k2 < 4; k2 = k2 + 1) begin                      // completion with nothing outstanding
                job_no = job_no + 1;
                j_data = k2; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2); set_prof(k2 % 3); set_real;
                u_mem.k_viol = 3; u_mem.k_viol_arg = (k2 == 0) ? 0 : (k2 == 1) ? 10 : (k2 == 2) ? 60 : 107;
                dr_mode = 3; j_scr = 0; j_idrnd = 0; probe_en = 0; j_tmo = 3000; abort_on_fault = (k2 != 1);
                run_neg(8'h0B, ID_FLTINT, 3, 0, 8, 0);
                u_mem.set_ideal; abort_on_fault = 1'b1;
            end
            for (k2 = 0; k2 < 3; k2 = k2 + 1) begin                      // stray read beat after all beats were read
                job_no = job_no + 1;
                j_data = k2; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2); set_prof(k2 % 2); set_real;
                u_mem.k_viol = 2; u_mem.k_viol_arg = 108; u_mem.k_junk = (k2 == 2);
                dr_mode = 3; j_scr = 0; j_idrnd = 0; probe_en = 0; j_tmo = 3000; abort_on_fault = (k2 != 1);
                run_stray;
                u_mem.set_ideal; abort_on_fault = 1'b1;
            end
            for (k2 = 0; k2 < 3; k2 = k2 + 1) begin                      // lone wr_err while no write can be in flight
                job_no = job_no + 1;
                j_data = k2; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2); set_prof(k2); set_real;
                u_mem.k_viol = 4; u_mem.k_viol_arg = (k2 == 0) ? 0 : (k2 == 1) ? 30 : 100;
                dr_mode = 0; j_scr = (k2 & 1); j_idrnd = 0; probe_en = 0; j_tmo = 6000;
                run_pos;
                `CHK(ID_FLTINT, u_mem.viol_fired == 1, "lone wr_err injection did not fire (test setup)")
                u_mem.set_ideal;
            end
            sb_applied = 0;                                              // nc_start while busy
            for (k2 = 0; k2 < 16; k2 = k2 + 1) begin
                job_no = job_no + 1;
                j_data = k2 % n_data; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2 % 3); set_prof(k2 % 2); set_real;
                dr_mode = 3; j_scr = (k2 & 1); j_idrnd = 0; probe_en = 0; j_tmo = 4000; abort_on_fault = 1'b1;
                case (k2)
                    0: run_startbusy(1);   1: run_startbusy(3);    2: run_startbusy(20);   3: run_startbusy(60);
                    4: run_startbusy(100); 5: run_startbusy(150);  6: run_startbusy(200);  7: run_startbusy(250);
                    8: run_startbusy(300); 9: run_startbusy(320);  10: run_startbusy(335); 11: run_startbusy(345);
                    12: run_startbusy(360); 13: run_startbusy(-1); 14: run_startbusy(-1);  default: run_startbusy(2);
                endcase
                u_mem.set_ideal;
            end
            `CHK(ID_JOB, sb_applied >= 10, "start-while-busy test applied to fewer than 10 job phases (test setup)")
        end
    endtask

    task group_reset;
        integer k2;
        begin
            for (k2 = 0; k2 < (quick ? 30 : 110); k2 = k2 + 1) begin
                job_no = job_no + 1;
                j_data = k2 % 2; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2 % 4);
                set_prof((k2 % 3 == 0) ? 1 : (k2 % 3 == 1) ? 2 : 0);
                set_real; dr_mode = (k2 % 2) ? 3 : 0; j_scr = (k2 & 1); j_idrnd = 0; probe_en = 0; j_tmo = 3000;
                abort_on_fault = 1'b1;
                mism_printed = 0;
                prep_mem; sq_en = 1'b0; wait_idle; dr_cnt = 0; dr_fired = 1'b0;
                do_start;
                ticks(k2 * 4 + (k2 % 4));          // reset point sweeps the whole job, done pending and idle
                dut_reset((k2 % 5 == 0) ? 20 : 8);
                u_mem.set_ideal;
                // the DDR side has orphaned everything; the next job must run clean
                job_pos(k2 % 2, (k2 % 7), (k2 % 3), (k2 % 3), 2 * (k2 % 5), k2 & 1, 0);
            end
            for (k2 = 0; k2 < 6; k2 = k2 + 1) begin                // nc_start presented during dp reset: ignored
                job_no = job_no + 1;
                j_data = k2 % 2; j_poke_pos = -1; j_cycmax = 0; j_fast = 1'b0; set_place(k2 % 3); set_prof(k2 % 3); set_real;
                dr_mode = 0; j_scr = 0; j_idrnd = 0; probe_en = 0; j_tmo = 3000; abort_on_fault = 1'b1;
                prep_mem; sq_en = 1'b0;
                reset_with_start(8 + (k2 % 3), k2 % 2);
                job_pos(k2 % 2, (k2 % 5), (k2 % 3), (k2 % 3), 2, k2 & 1, 0);
            end
        end
    endtask

`ifndef USE_REF_DUT
    reg [31:0]  ext_cfg [0:511];
    reg [255:0] ext_in_a [0:32767];
    reg [255:0] ext_in_b [0:32767];
    reg [255:0] ext_exp  [0:49151];

    task group_ext;
        integer nc, ci, bi, by, wait_c;
        integer c_node, c_op, c_prof, c_flags, c_c, c_h, c_w, c_cin, c_ih, c_iw;
        integer c_pw0, c_pw1, c_ao, c_al, c_bo, c_bl, c_eo, c_eb, c_el, c_gold;
        reg [31:0] sa, sb, da;
        reg [255:0] got_w, exp_w;
        begin
            mon_en = 1'b0; abort_on_fault = 1'b1;
            for (ci = 0; ci < 512; ci = ci + 1) ext_cfg[ci] = 32'd0;
            $readmemh({vecdir, "/ext_cfg.hex"}, ext_cfg);
            $readmemh({vecdir, "/ext_in_a.hex256"}, ext_in_a);
            $readmemh({vecdir, "/ext_in_b.hex256"}, ext_in_b);
            $readmemh({vecdir, "/ext_exp.hex256"}, ext_exp);
            nc = ext_cfg[0];
            `CHK(ID_JOB, nc >= 13 && nc <= 24, "ext vector case count valid")
            for (ci = 0; ci < nc; ci = ci + 1) begin
                c_node  = ext_cfg[1 + ci * 20 + 0];
                c_op    = ext_cfg[1 + ci * 20 + 1];
                c_prof  = ext_cfg[1 + ci * 20 + 2];
                c_flags = ext_cfg[1 + ci * 20 + 3];
                c_c     = ext_cfg[1 + ci * 20 + 4];
                c_h     = ext_cfg[1 + ci * 20 + 5];
                c_w     = ext_cfg[1 + ci * 20 + 6];
                c_cin   = ext_cfg[1 + ci * 20 + 7];
                c_ih    = ext_cfg[1 + ci * 20 + 8];
                c_iw    = ext_cfg[1 + ci * 20 + 9];
                c_pw0   = ext_cfg[1 + ci * 20 + 10];
                c_pw1   = ext_cfg[1 + ci * 20 + 11];
                c_ao    = ext_cfg[1 + ci * 20 + 12];
                c_al    = ext_cfg[1 + ci * 20 + 13];
                c_bo    = ext_cfg[1 + ci * 20 + 14];
                c_bl    = ext_cfg[1 + ci * 20 + 15];
                c_eo    = ext_cfg[1 + ci * 20 + 16];
                c_eb    = ext_cfg[1 + ci * 20 + 17];
                c_el    = ext_cfg[1 + ci * 20 + 18];
                c_gold  = ext_cfg[1 + ci * 20 + 19];

                if (!quick || c_eb <= 100000) begin
                    sa = 32'h1000_0000;
                    sb = 32'h1006_0000;
                    da = 32'h100C_0000;
                    u_mem.win_base = 32'h1000_0000;
                    for (bi = 0; bi < c_al; bi = bi + 1) u_mem.mem[bi] = ext_in_a[c_ao + bi];
                    for (bi = 0; bi < c_bl; bi = bi + 1) u_mem.mem[(32'h60000 >> 5) + bi] = ext_in_b[c_bo + bi];
                    for (bi = 0; bi < c_el + 4; bi = bi + 1) u_mem.mem[(32'hC0000 >> 5) + bi] = {8{32'hA5A5_A5A5}};

                    u_mem.set_ideal;
                    if (ci % 3 == 1) begin
                        u_mem.k_rq_pct = 192; u_mem.k_lat_min = 0; u_mem.k_lat_max = 6; u_mem.k_gap_pct = 48;
                        u_mem.k_wq_pct = 192; u_mem.k_ack_min = 1; u_mem.k_ack_max = 6; u_mem.k_junk = 1;
                    end else if (ci % 3 == 2) begin
                        u_mem.k_lat_min = 4; u_mem.k_lat_max = 4; u_mem.k_ack_min = 4; u_mem.k_ack_max = 4;
                    end
                    u_mem.exp_rd_base = sa; u_mem.exp_rd_nbeats = c_al;
                    u_mem.exp_rd_b_en = (c_bl > 0) ? 1'b1 : 1'b0;
                    u_mem.exp_rd_b_base = sb; u_mem.exp_rd_b_nbeats = c_bl;
                    u_mem.exp_wr_base = da; u_mem.exp_wr_nbytes = c_eb;
                    u_mem.chk_en = 1'b1;
                    u_mem.clr_job;

                    nc_node = c_node[7:0]; nc_op = c_op[3:0]; nc_profile = c_prof[3:0]; nc_flags = c_flags[7:0];
                    nc_c = c_c[7:0]; nc_h = c_h[9:0]; nc_w = c_w[9:0];
                    nc_cin = c_cin[7:0]; nc_in_h = c_ih[9:0]; nc_in_w = c_iw[9:0];
                    nc_src_a_base = sa; nc_src_b_base = sb; nc_dst_base = da;
                    nc_param_w0 = c_pw0; nc_param_w1 = c_pw1; nc_param_w2 = 32'd0; nc_param_w3 = 32'd0;
                    nc_frame_cfg = 840'd0;
                    nc_frame_cfg[159:96]  = 64'h0000_0000_0000_0001 + ci;
                    nc_frame_cfg[95:32]   = 64'hABCD_0000_0000_0001 + ci;
                    nc_frame_cfg[223:192] = 32'h2000_0000 + ci;
                    nc_frame_cfg[255:224] = 32'h3000_0000 + ci;
                    nc_frame_cfg[287:256] = 32'h4000_0000 + ci;
                    nc_frame_cfg[415:320] = 96'h0102030405060708090A0B0C;
                    nc_frame_cfg[767:672] = 96'h0102030405060708090A0B0C;
                    nc_frame_cfg[479:416] = 64'h0000_0000_0000_0001 + ci;
                    nc_frame_cfg[671:608] = 64'hABCD_0000_0000_0001 + ci;
                    nc_frame_cfg[799:768] = 32'h5000_0000 + ci;
                    nc_frame_cfg[838:832] = 7'h77; nc_frame_cfg[839] = 1'b1;

                    job_no = job_no + 1;
                    nc_start = 1'b1; tick; nc_start = 1'b0;
                    if (ci & 1) begin
                        nc_op = 4'hF; nc_profile = 4'hF; nc_src_a_base = 32'hDEAD_BEEF; nc_dst_base = 32'hBAD0_0000;
                    end
                    wait_c = 0;
                    while (!nc_done_valid && !nc_fault && wait_c < 2000000) begin tick; wait_c = wait_c + 1; end
                    `CHK(ID_JOB, nc_done_valid === 1'b1 && nc_fault === 1'b0, "ext job completed without fault")
                    `CHK(ID_JOB, u_mem.err_rdreq == 0 && u_mem.err_rdcov == 0 && u_mem.err_wrreq == 0 && u_mem.err_wrcov == 0 && u_mem.err_win == 0,
                         "ext job DDR protocol and single-access checks clean")
                    r_done_ready = 1'b1; tick; r_done_ready = 1'b0;
                    ticks(3);
                    `CHK(ID_JOB, nc_busy === 1'b0 && nc_done_valid === 1'b0, "ext job idle after done_ready")

                    for (by = 0; by < c_eb; by = by + 1) begin : ext_cmp
                        got_w = u_mem.mem[(32'hC0000 >> 5) + (by >> 5)];
                        exp_w = ext_exp[c_eo + (by >> 5)];
                        if (got_w[8 * (by & 31) +: 8] !== exp_w[8 * (by & 31) +: 8]) begin
                            `CHK(c_gold ? ID_GOLD : ID_ARITH, 1'b0, "ext result byte mismatch vs oracle/golden")
                            disable ext_cmp;
                        end
                    end
                    `CHK(c_gold ? ID_GOLD : ID_ARITH, 1'b1, "ext result byte-exact match")
                    $display("TB_P10_NONCONV_EXEC: INFO ext[%0d] node=%0d op=%0d prof=%0d %0dx%0dx%0d bytes=%0d gold=%0d cyc=%0d PASS",
                             ci, c_node, c_op, c_prof, c_c, c_h, c_w, c_eb, c_gold, wait_c);
                end
            end
            u_mem.chk_en = 1'b0; u_mem.set_ideal;
            u_mem.win_base = 32'h1000_0000;
            for (bi = 0; bi < 320; bi = bi + 1) u_mem.mem[bi] = 256'd0;
            u_mem.mem[(127 * 80) >> 5][8 * ((127 * 80) & 31) +: 8] = 8'hFF;
            nc_node = 8'd81; nc_op = 4'd3; nc_profile = 4'd6; nc_flags = 8'h02;
            nc_c = 8'd128; nc_h = 10'd1; nc_w = 10'd40; nc_cin = 8'd128; nc_in_h = 10'd2; nc_in_w = 10'd40;
            nc_src_a_base = 32'h1000_0000; nc_dst_base = 32'h100C_0000;
            nc_start = 1'b1; tick; nc_start = 1'b0;
            wait_c = 0;
            while (!nc_done_valid && !nc_fault && wait_c < 200000) begin tick; wait_c = wait_c + 1; end
            `CHK(ID_FLTNEG, nc_fault === 1'b1 && nc_fault_code === 8'h09, "ext MEAN2 ch127 negative -> 0x09")
            rst_n = 1'b0; m_rst_n = 1'b0; ticks(4); rst_n = 1'b1; m_rst_n = 1'b1; ticks(4);
        end
    endtask
`endif

    initial begin : main
        nchk = 0; nerr = 0; first_fail_id = -1; job_no = 0; cyc = 0; finished = 0; sb_applied = 0;
        for (i = 0; i < 32; i = i + 1) begin id_n[i] = 0; id_e[i] = 0; end
        rst_n = 1'b0; m_rst_n = 1'b0; tb_abort = 1'b0; abort_on_fault = 1'b1; abort_fault_q = 1'b0;
        nc_start = 1'b0; r_done_ready = 1'b0; dr_mode = 3; dr_wait = 0; dr_cnt = 0; dr_fired = 1'b0;
        pf_rq = 0; pf_rd = 0; pf_wq = 0; pf_dr = 0; pf_wr = 0;
        mon_en = 1'b0; x_en = 1'b0; sq_en = 1'b0; probe_en = 1'b0; j_fast = 1'b0;
        job_active = 1'b0; fault_seen = 1'b0; done_seen = 1'b0; pop_seen = 1'b0; prev_dv_wait = 1'b0;
        idle_since = 0; obl_h = 0; obl_t = 0; obl_n = 0; s_n_pop = 0; s_start_cyc = 0; s_last_ev = 0; s_rqv_cyc = 0; s_wqv_cnt = 0;
        tbs = 32'h1BAD_C0DE; drs = 32'h0C0F_FEE1;
        failfast = $test$plusargs("FAILFAST");
        quick = $test$plusargs("QUICK");
        negall = $test$plusargs("NEGALL");
        if (!$value$plusargs("ONLY=%d", only_group)) only_group = 0;
        if ($value$plusargs("SEED=%d", seed_arg)) tbs = tbs ^ (seed_arg * 32'h9E37_79B1);
        nc_node = 0; nc_op = 0; nc_profile = 0; nc_c = 0; nc_h = 0; nc_w = 0; nc_cin = 0; nc_in_h = 0; nc_in_w = 0;
        nc_src_a_base = 0; nc_dst_base = 0; nc_flags = 0; nc_src_b_base = 0; nc_param_w0 = 0; nc_param_w1 = 0;
        nc_param_w2 = 0; nc_param_w3 = 0; nc_model = 0; nc_frame_id = 0; nc_frame_cfg = 840'd0;
        #5;                                  // let the model initial block finish
        // ---------------- vectors
        if (!$value$plusargs("VECDIR=%s", vecdir)) setup_fail("missing +VECDIR (vector directory made by p10_nc_ref.py gen)");
        $readmemh({vecdir, "/nc_cfg.hex"}, cfg);
        if (cfg[31] !== 32'hC0DE0A01 || (^cfg[0]) === 1'bx) setup_fail("nc_cfg.hex missing or corrupt");
        n_data = cfg[0]; n_gold = cfg[1];
        if (n_data < 4 || n_data > MAXD) setup_fail("vector configuration invalid (dataset count)");
        $readmemh({vecdir, "/nc_in.hex256"}, data_in, 0, n_data * 108 - 1);
        $readmemh({vecdir, "/nc_exp.hex256"}, data_exp, 0, n_data * 3 - 1);
        cfg_src = cfg[2]; cfg_dst = cfg[3]; cfg_node = cfg[4]; cfg_op = cfg[5]; cfg_prof = cfg[6]; cfg_flags = cfg[7];
        cfg_c = cfg[8]; cfg_h = cfg[9]; cfg_w = cfg[10]; cfg_cin = cfg[11]; cfg_inh = cfg[12]; cfg_inw = cfg[13];
        if (cfg[14] != 108 || cfg[15] != 3) setup_fail("vector configuration invalid (beat counts)");
        if ((^data_in[n_data * 108 - 1]) === 1'bx || (^data_exp[n_data * 3 - 1]) === 1'bx)
            setup_fail("vector files incomplete");
        $display("TB_P10_NONCONV_EXEC: vectors: %0d datasets (%0d golden), node %0d op %0d profile %0d src 0x%08h dst 0x%08h flags 0x%02h",
                 n_data, n_gold, cfg_node, cfg_op, cfg_prof, cfg_src, cfg_dst, cfg_flags);
        if (n_gold == 0) $display("TB_P10_NONCONV_EXEC: NOTE golden datasets absent (BLOCKED): synthetic data only");
        // fill the whole memory window with non-negative background
        for (i = 0; i < 32768; i = i + 1) u_mem.mem[i] = urnd_beat7(0);
        u_mem.set_ideal;

        // ---------------- power-up reset (data registers hold X until the first job)
        rst_n = 1'b0;
        ticks(3);
        mon_en = 1'b1;
        ticks(9);
        x_en = 1'b1;
        `CHK(ID_RST, nc_busy === 1'b0 && nc_done_valid === 1'b0 && nc_fault === 1'b0 && nc_progress === 1'b0 &&
             rq_valid === 1'b0 && wq_valid === 1'b0, "executor not idle at the end of the power-up reset")
        rst_n = 1'b1; m_rst_n = 1'b1;
        ticks(40);                          // idle: no progress pulse, no request, no fault
        `CHK(ID_IDLE, nc_busy === 1'b0 && nc_done_valid === 1'b0 && nc_fault === 1'b0 && rq_valid === 1'b0 &&
             wq_valid === 1'b0, "executor not idle after power-up")

        // first job right after power-up (always)
        job_pos(0, 0, 0, 0, 0, 0, 0);
        cyc_ideal = cycles_last;
        $display("TB_P10_NONCONV_EXEC: INFO power-up job, ideal memory: nc_start -> nc_done_valid = %0d cycles", cyc_ideal);

        if (only_group == 0 || only_group == 1)  group_golden;
        if (only_group == 0 || only_group == 2)  group_datasets;
        if (only_group == 0 || only_group == 3)  group_places;
        if (only_group == 0 || only_group == 4)  group_hold;
        if (only_group == 0 || only_group == 5)  group_slow;
        if (only_group == 0 || only_group == 6)  group_timeouts;
        if (only_group == 0 || only_group == 7)  group_rderr;
        if (only_group == 0 || only_group == 8)  group_wrerr;
        if (only_group == 0 || only_group == 9)  group_negbyte;
        if (only_group == 0 || only_group == 10) group_opprof;
        if (only_group == 0 || only_group == 11) group_geom;
        if (only_group == 0 || only_group == 12) group_violations;
        if (only_group == 0 || only_group == 13) group_reset;
        if (only_group == 0 || only_group == 14) group_fastb2b;
`ifndef USE_REF_DUT
        if (only_group == 0 || only_group == 15) group_ext;
`endif

        $display("TB_P10_NONCONV_EXEC: INFO jobs run %0d, cycles %0d, ideal-memory latency %0d, S6-memory latency %0d",
                 job_no, cyc, cyc_ideal, cyc_s6);
        ticks(5);
        finish_tb;
    end
endmodule
