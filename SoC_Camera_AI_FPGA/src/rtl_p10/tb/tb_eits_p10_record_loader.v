// P10 CR-P0-05 record loader testbench.
//
// Checks:
//   1. one record bit-exact,
//   2. all 84 records bit-exact with random bundle/DMA backpressure,
//   3. bad header magic, bad section length, bad record CRC, DMA error,
//   4. node >= 84 rejection,
//   5. canonical command/proof/release intrinsic oracle (parent adapter)
//      and canonical source/weight/output binding oracle (tile controller),
//   6. DMA last framing (F-RL-01): `last` raised before the final beat of a
//      burst and `last` missing on the final beat, at every beat of every
//      burst of a cold node load (16 header + 13/10/11/2/4/1 section beats, 57
//      scenarios) and inside the second node of a back-to-back load: the loader
//      must raise fault kind 7 (E_PROTO, cause 0x09) within the CRC window of
//      the offending beat, never present a bundle and issue no further DMA
//      request (the DMA timeout, 65,535 cycles, must not be what catches it),
//   7. request FIFO credit (F-RL-03): with the bundle held at the sequencer
//      only 5 requests are accepted (4 queued + 1 in flight), req_ready/credit
//      go low, a request offered while the credit is exhausted is not accepted
//      and raises no fault, and all requests are served in order afterwards.
//
// Required plusarg: +HEXDIR=<dir>, the directory written by
//   tools/gen_p10_records.py --hex-dir <dir>
// (bundle.hex256, exp_cmd/proof/release/desc/frame/meta.hex).  There is no
// built-in default: a missing plusarg or an unreadable vector file prints
// "TB_P10_RECORD: FAIL ..." and terminates with a non-zero exit status.  The
// runner Verification/p10rtl/run_rtl_p10_tbs.sh regenerates the vectors and
// passes +HEXDIR itself.

`timescale 1ns/1ps

module tb_eits_p10_record_loader #(parameter SINGLE_BEAT=1'b0);

    localparam integer NBEATS = 3460;
    localparam [31:0] RECORD_BASE = 32'h1028_0000;
    localparam integer CLK_NS = 10;

    reg clk;
    reg rst_n;
    reg clear;
    reg soft_reset;
    reg [31:0] record_base;

    reg        req_valid;
    wire       req_ready;
    reg  [7:0] req_node;
    reg  [7:0] req_layer;
    wire [2:0] req_credit;

    wire       done_valid;
    wire [7:0] done_node;
    wire [7:0] done_layer;
    wire       fault;
    wire [7:0] fault_code;
    wire [3:0] error_kind;
    wire       busy;
    wire [7:0] active_node;
    wire [7:0] active_layer;

    wire          bundle_valid;
    wire          bundle_ready;
    wire [7:0]    bundle_node;
    wire [7:0]    bundle_layer;
    wire [7:0]    bundle_model;
    wire [7:0]    bundle_op;
    wire [7:0]    bundle_profile;
    wire [7:0]    bundle_meta_layer;
    wire [7:0]    bundle_flags;
    wire [31:0]   bundle_seed;
    wire [3311:0] bundle_cmd;
    wire [2548:0] bundle_proof;
    wire [2586:0] bundle_release;
    wire [334:0]  bundle_desc;
    wire [839:0]  bundle_frame;

    wire          dma_req_valid;
    wire          dma_req_ready;
    wire [31:0]   dma_req_addr;
    wire [15:0]   dma_req_beats;
    wire          dma_rdata_valid;
    wire          dma_rdata_ready;
    wire [255:0]  dma_rdata;
    wire          dma_rdata_last;
    wire          dma_rdata_error;

    // ------------------------------------------------------------------
    // expected data
    // ------------------------------------------------------------------
    reg [255:0]  bundle_beats [0:NBEATS-1];
    reg [3311:0] exp_cmd     [0:83];
    reg [2548:0] exp_proof   [0:83];
    reg [2586:0] exp_release [0:83];
    reg [334:0]  exp_desc    [0:83];
    reg [839:0]  exp_frame   [0:83];
    reg [255:0]  exp_meta    [0:83];

    // vector directory, taken from +HEXDIR= (no default)
    string hexdir;

    integer checks;
    integer errors;
    reg [2:0] corrupt_mode;
    reg       bp_enable;
    reg [15:0] lfsr;

    // ------------------------------------------------------------------
    // clock and LFSR
    // ------------------------------------------------------------------
    initial clk = 1'b0;
    always #(CLK_NS/2) clk = ~clk;

    always @(posedge clk) begin
        if (!rst_n)
            lfsr <= 16'hACE1;
        else
            lfsr <= {lfsr[14:0], lfsr[15] ^ lfsr[13] ^ lfsr[12] ^ lfsr[10]};
    end

    reg          dma_active;
    reg [31:0]   dma_addr;
    reg [15:0]   dma_beats;
    reg [15:0]   dma_idx;
    reg [255:0]  dma_data;
    reg          dma_valid;
    reg          dma_last;
    reg          dma_error;
    reg [3:0]    dma_gap;

    // DMA `last` framing injection (F-RL-01).  lm_mode: 0 none, 1 early last (last on beat lm_beat of a
    // longer burst, the burst then continues), 2 missing last (the final beat carries no last, no extra
    // beat).  lm_req numbers the DMA requests since reset: 0 header, 1 CMD, 2 PROOF, 3 RELEASE, 4 DESC,
    // 5 FRAME, 6 META of the first node, 7.. the second node.
    localparam integer LM_NONE = 0, LM_EARLY = 1, LM_MISSING = 2;
    integer      lm_mode;
    integer      lm_req;
    integer      lm_beat;
    integer      dma_req_cnt;       // DMA requests accepted since reset
    integer      dma_cur_req;       // number of the request being served
    integer      cyc_cnt = 0;       // free running clock counter
    reg          lm_hit;            // the offending beat has been taken by the loader
    integer      lm_hit_cyc;        // cycle in which it was taken
    reg          hold_bundle;       // the sequencer does not take the bundle
    integer      bun_cnt;           // bundle handshakes since the last clear
    integer      done_cnt;          // done pulses since the last clear
    reg [7:0]    bun_log  [0:15];
    reg [7:0]    done_log [0:15];
    integer      acc_cnt;           // accepted requests since the last clear

    always @(posedge clk) cyc_cnt <= cyc_cnt + 1;

    assign dma_req_ready = !dma_active && !dma_valid;
    assign dma_rdata_valid = dma_valid;
    assign dma_rdata = dma_data;
    assign dma_rdata_last = dma_last;
    assign dma_rdata_error = dma_error;

    // ------------------------------------------------------------------
    always @(posedge clk) if (SINGLE_BEAT && rst_n && dma_req_valid && dma_req_ready)
        if (dma_req_beats !== 16'd1) $fatal(1, "expected one R0 beat per request");
    // DUTs
    // ------------------------------------------------------------------
    eits_p10_record_loader #(.TIMEOUT_CYCLES(16'hFFFF), .SINGLE_BEAT(SINGLE_BEAT)) u_loader (
        .clk(clk), .rst_n(rst_n), .clear(clear), .soft_reset(soft_reset),
        .record_base(record_base),
        .req_valid(req_valid), .req_ready(req_ready), .req_node(req_node),
        .req_layer(req_layer), .req_credit(req_credit),
        .done_valid(done_valid), .done_node(done_node), .done_layer(done_layer),
        .fault(fault), .fault_code(fault_code), .error_kind(error_kind),
        .busy(busy), .active_node(active_node), .active_layer(active_layer),
        .bundle_valid(bundle_valid), .bundle_ready(bundle_ready),
        .bundle_node(bundle_node), .bundle_layer(bundle_layer),
        .bundle_model(bundle_model), .bundle_op(bundle_op),
        .bundle_profile(bundle_profile), .bundle_meta_layer(bundle_meta_layer),
        .bundle_flags(bundle_flags), .bundle_seed(bundle_seed),
        .bundle_cmd(bundle_cmd),
        .bundle_proof(bundle_proof), .bundle_release(bundle_release),
        .bundle_desc(bundle_desc), .bundle_frame(bundle_frame),
        .dma_req_valid(dma_req_valid), .dma_req_ready(dma_req_ready),
        .dma_req_addr(dma_req_addr), .dma_req_beats(dma_req_beats),
        .dma_rdata_valid(dma_rdata_valid), .dma_rdata_ready(dma_rdata_ready),
        .dma_rdata(dma_rdata), .dma_rdata_last(dma_rdata_last),
        .dma_rdata_error(dma_rdata_error)
    );

    // ------------------------------------------------------------------
    // DMA read model
    // ------------------------------------------------------------------
    function [255:0] get_beat;
        input [31:0] addr;
        input [15:0] idx;
        reg [31:0] bi;
        reg [255:0] v;
        begin
            bi = (addr - RECORD_BASE) >> 5;
            v = 256'd0;
            if ((addr >= RECORD_BASE) && (((addr - RECORD_BASE) & 32'h1F) == 0)
                && ((bi + idx) < NBEATS))
                v = bundle_beats[bi + idx];
            if ((corrupt_mode == 3'd1) && (addr == RECORD_BASE) && (idx == 0))
                v[31:0] = v[31:0] ^ 32'hFFFF_FFFF;
            if ((corrupt_mode == 3'd2) && (bi + idx == 2))
                v[24*8 +: 32] = v[24*8 +: 32] ^ 32'h0000_0001;
            if ((corrupt_mode == 3'd3) && (addr == (RECORD_BASE + 32'h200)) && (idx == 0))
                v[0] = ~v[0];
            get_beat = v;
        end
    endfunction

    function get_dma_error;
        input [31:0] addr;
        input [15:0] idx;
        reg [31:0] bi;
        begin
            bi = (addr - RECORD_BASE) >> 5;
            get_dma_error = 1'b0;
            if ((addr < RECORD_BASE) || (((addr - RECORD_BASE) & 32'h1F) != 0)
                || ((bi + idx) >= NBEATS))
                get_dma_error = 1'b1;
            if ((corrupt_mode == 3'd4) && (addr == (RECORD_BASE + 32'h200))
                && (idx == 0))
                get_dma_error = 1'b1;
        end
    endfunction

    // `last` of the beat idx of a burst of `beats` beats, with the framing injection applied to the
    // burst number dma_cur_req
    function get_dma_last;
        input [15:0] idx;
        input [15:0] beats;
        reg final_beat;
        begin
            final_beat = (idx + 16'd1 == beats);
            get_dma_last = final_beat;
            if ((lm_mode == LM_EARLY) && (dma_cur_req == lm_req) && (idx == lm_beat) && !final_beat)
                get_dma_last = 1'b1;
            if ((lm_mode == LM_MISSING) && (dma_cur_req == lm_req) && final_beat)
                get_dma_last = 1'b0;
        end
    endfunction

    // the beat idx of the current burst is the one that carries the injected framing error
    function is_offending_beat;
        input [15:0] idx;
        input [15:0] beats;
        begin
            is_offending_beat = 1'b0;
            if ((lm_mode == LM_EARLY) && (dma_cur_req == lm_req) && (idx == lm_beat) && (idx + 16'd1 != beats))
                is_offending_beat = 1'b1;
            if ((lm_mode == LM_MISSING) && (dma_cur_req == lm_req) && (idx + 16'd1 == beats))
                is_offending_beat = 1'b1;
        end
    endfunction

    always @(posedge clk) begin
        if (!rst_n) begin
            dma_active <= 1'b0;
            dma_addr   <= 32'd0;
            dma_beats  <= 16'd0;
            dma_idx    <= 16'd0;
            dma_data   <= 256'd0;
            dma_valid  <= 1'b0;
            dma_last   <= 1'b0;
            dma_error  <= 1'b0;
            dma_gap    <= 4'd0;
            dma_req_cnt <= 0;
            dma_cur_req <= 0;
        end else begin
            if (dma_req_valid && dma_req_ready) begin
                dma_active <= 1'b1;
                dma_addr   <= dma_req_addr;
                dma_beats  <= dma_req_beats;
                dma_idx    <= 16'd0;
                dma_gap    <= 4'd0;
                dma_cur_req <= dma_req_cnt;
                dma_req_cnt <= dma_req_cnt + 1;
            end else if (dma_active && !dma_valid) begin
                if (dma_gap != 4'd0) begin
                    dma_gap <= dma_gap - 4'd1;
                end else begin
                    dma_valid <= 1'b1;
                    dma_data  <= get_beat(dma_addr, dma_idx);
                    dma_last  <= get_dma_last(dma_idx, dma_beats);
                    dma_error <= get_dma_error(dma_addr, dma_idx);
                    dma_gap   <= bp_enable ? lfsr[3:1] : 4'd0;
                end
            end
            if (dma_valid && dma_rdata_ready) begin
                dma_valid <= 1'b0;
                if (is_offending_beat(dma_idx, dma_beats)) begin
                    lm_hit     <= 1'b1;
                    lm_hit_cyc <= cyc_cnt;
                end
                if (dma_idx + 16'd1 == dma_beats)
                    dma_active <= 1'b0;
                else
                    dma_idx <= dma_idx + 16'd1;
            end
        end
    end

    assign bundle_ready = hold_bundle ? 1'b0 : (bp_enable ? lfsr[0] : 1'b1);

    // handshake monitors (bundle / done / request), cleared by the main thread between scenarios
    always @(posedge clk) begin
        if (bundle_valid && bundle_ready) begin
            if (bun_cnt < 16) bun_log[bun_cnt] <= bundle_node;
            bun_cnt <= bun_cnt + 1;
        end
        if (done_valid) begin
            if (done_cnt < 16) done_log[done_cnt] <= done_node;
            done_cnt <= done_cnt + 1;
        end
        if (req_valid && req_ready) acc_cnt <= acc_cnt + 1;
    end

    // ------------------------------------------------------------------
    // dynamic record builders (the top would drive these from stores/hub)
    // ------------------------------------------------------------------
    function [135:0] make_pool_status;
        input [3311:0] c;
        reg [63:0] gen;
        reg [135:0] v;
        begin
            gen = c[1827:1764];
            v = 136'd0;
            v[0] = 1'b1;
            v[1] = 1'b1;
            v[2] = 1'b0;
            v[3] = 1'b0;
            v[4] = 1'b1;
            v[5] = 1'b1;
            v[6] = 1'b1;
            v[7] = 1'b1;
            v[71:8]   = gen;
            v[135:72] = gen;
            make_pool_status = v;
        end
    endfunction

    function [142:0] make_weight_binding;
        input [3311:0] c;
        reg [142:0] v;
        begin
            v = 143'd0;
            v[2:0]   = 3'd3;
            v[3]     = 1'b1;
            v[35:4]  = c[1671:1640];
            v[67:36] = c[1703:1672];
            v[68]    = 1'b1;
            v[78:69] = c[1713:1704];
            v[142:79] = c[1639:1576];
            make_weight_binding = v;
        end
    endfunction

    function [532:0] make_output_binding;
        input [3311:0] c;
        reg [532:0] v;
        begin
            v = 533'd0;
            v[1:0]   = 2'd2;
            v[5:2]   = 4'd2;
            v[69:6]  = c[2156:2093];
            v[133:70] = c[63:0];
            v[165:134] = c[2188:2157];
            v[197:166] = c[2220:2189];
            v[532:198] = c[2555:2221];
            make_output_binding = v;
        end
    endfunction

    function [148:0] make_done_record;
        input [3311:0] c;
        reg [8:0] pix;
        reg [6:0] kb;
        reg [15:0] channels, base, live16;
        reg [4:0] live;
        reg [31:0] useful, dense_lim;
        reg [148:0] v;
        begin
            pix = c[224:216];
            kb  = c[1746:1740];
            channels = c[87:72];
            base = c[103:88];
            live16 = channels - base;
            live = (live16 >= 16'd12) ? 5'd12 : live16[4:0];
            useful = ({23'd0, pix} * {27'd0, live}) <<
                     ((c[2092:2091] == 2'd1) ? 2 : 0);
            dense_lim = {23'd0, pix} * {25'd0, kb};
            v = 149'd0;
            v[63:0]    = c[63:0];
            v[95:64]   = c[95:64];
            v[111:96]  = dense_lim[15:0];
            v[127:112] = dense_lim[15:0];
            v[135:128] = pix[7:0];
            v[148:136] = useful[12:0];
            make_done_record = v;
        end
    endfunction

    // ------------------------------------------------------------------
    // canonical parent-adapter oracle wrapper
    // ------------------------------------------------------------------
    reg          adapter_rst_n;
    reg          adapter_setup_valid;
    reg          adapter_proof_valid;
    reg          adapter_done_valid;
    reg          adapter_release_valid;
    reg  [3311:0] adapter_cmd;
    reg  [2548:0] adapter_proof_in;
    reg  [2586:0] adapter_release_in;
    reg  [148:0]  adapter_done_record;
    wire          adapter_setup_ready;
    wire          adapter_conv_cmd_valid;
    wire          adapter_release_ready;
    wire          adapter_obs_W;
    wire          adapter_obs_O;
    wire [2548:0] adapter_retained_proof;
    wire [1:0]    adapter_phase;

    eits_conv_parent_adapter u_adapter (
        .clk(clk), .rst_n(adapter_rst_n),
        .guard_failed(1'b0), .guard_kill(1'b0),
        .setup_valid(adapter_setup_valid), .setup_command(adapter_cmd),
        .proof_valid(adapter_proof_valid), .proof_record(adapter_proof_in),
        .conv_cmd_ready(1'b1), .conv_candidate_cmd_ready(1'b0),
        .conv_retained_command(adapter_cmd),
        .conv_plan_ready(1'b0), .conv_candidate_plan_ready(1'b0),
        .conv_done_valid(adapter_done_valid),
        .conv_candidate_done_valid(1'b0), .conv_done_ready(1'b1),
        .conv_done_record(adapter_done_record),
        .parent_source_status(make_pool_status(adapter_cmd)),
        .parent_weight_bind(make_weight_binding(adapter_cmd)),
        .parent_output_bind(make_output_binding(adapter_cmd)),
        .parent_weight_read_reserved(1'b1),
        .parent_output_fill_reserved(1'b1),
        .parent_numeric_registry_verified(1'b1),
        .parent_numeric_quiescent(1'b1),
        .parent_hub_empty_raw(1'b1),
        .parent_weight_read_idle_raw(1'b1),
        .release_valid(adapter_release_valid),
        .release_record(adapter_release_in),
        .setup_ready(adapter_setup_ready),
        .candidate_setup_ready(),
        .conv_cmd_valid(adapter_conv_cmd_valid),
        .conv_cmd_record(),
        .conv_cmd_registry_valid(),
        .conv_plan_valid(),
        .conv_plan_record(),
        .conv_plan_certified(),
        .release_ready(adapter_release_ready),
        .candidate_release_ready(),
        .retained_publication_valid(),
        .command_accepted(),
        .retained_proof(adapter_retained_proof),
        .adapter_phase(adapter_phase),
        .plan_exhausted(),
        .plan_index(),
        .obs_W(adapter_obs_W),
        .obs_O(adapter_obs_O),
        .obs_local_sticky(),
        .obs_current_code(),
        .obs_record_origin(),
        .obs_record_available(),
        .obs_transaction_tag(),
        .obs_context_tag(),
        .obs_source_tag(),
        .obs_destination_tag(),
        .obs_lane_error(),
        .observed_command(),
        .observed_proof(),
        .observed_release(),
        .observed_parent_bindings(),
        .observed_done(),
        .observed_extension_available(),
        .observed_reference_bundle(),
        .observed_reference_available(),
        .observed_reference_valid()
    );

    // ------------------------------------------------------------------
    // canonical tile-controller binding oracle wrapper
    // ------------------------------------------------------------------
    reg          ctrl_rst_n;
    reg          ctrl_cmd_valid;
    reg  [3311:0] ctrl_cmd;
    wire          ctrl_cmd_ready;
    wire          ctrl_obs_W;
    wire          ctrl_obs_O;
    wire [3311:0] ctrl_retained_command;

    eits_conv_tile_controller u_ctrl (
        .clk(clk), .rst_n(ctrl_rst_n),
        .guard_failed(1'b0), .guard_kill(1'b0),
        .cmd_valid(ctrl_cmd_valid), .cmd_ready(ctrl_cmd_ready),
        .candidate_cmd_ready(), .cmd_config(ctrl_cmd),
        .cmd_registry_valid(1'b1), .plan_valid(1'b0),
        .plan_ready(), .candidate_plan_ready(), .plan_record(285'd0),
        .plan_certified(1'b0),
        .source_pool_status(make_pool_status(ctrl_cmd)),
        .weight_binding(make_weight_binding(ctrl_cmd)),
        .output_binding(make_output_binding(ctrl_cmd)),
        .weight_read_reserved(1'b1), .output_fill_reserved(1'b1),
        .numeric_command_registry_valid(1'b0),
        .numeric_command_quiescent(1'b0),
        .src_ctl_valid(), .src_ctl_ready(1'b0),
        .src_candidate_ctl_ready(1'b0), .src_ctl_record(),
        .src_ctl_rsp_valid(1'b0), .src_candidate_ctl_rsp_valid(1'b0),
        .src_ctl_rsp_ready(), .src_ctl_rsp_record(165'd0),
        .src_dense_valid(), .src_dense_ready(1'b0),
        .src_candidate_dense_ready(1'b0), .src_dense_record(),
        .src_rsp_valid(1'b0), .src_candidate_rsp_valid(1'b0),
        .src_rsp_ready(), .src_rsp_record(1874'd0),
        .wt_rd_valid(), .wt_rd_ready(1'b0), .wt_candidate_rd_ready(1'b0),
        .wt_rd_record(), .wt_rsp_valid(1'b0), .wt_candidate_rsp_valid(1'b0),
        .wt_rsp_ready(), .wt_rsp_record(1646'd0),
        .num_owner_cmd_valid(), .num_owner_cmd_ready(1'b0),
        .num_owner_cmd_op(), .num_owner_cmd_producer(),
        .num_owner_cmd_numeric_lease(), .num_owner_cmd_job(),
        .num_owner_cmd_tag(), .num_owner_cmd_registry_valid(),
        .num_owner_cmd_quiescent(), .num_owner_cmd_reference_bundle(),
        .num_owner_cmd_reference_available(), .num_owner_cmd_reference_valid(),
        .num_owner_status(683'd0), .num_publication(91'd0),
        .num_mac_fresh(1'b0), .num_rq_credits(3'd0),
        .conv_join_drained(), .num_ctx_valid(), .num_ctx_ready(1'b0),
        .num_ctx_producer(), .num_ctx_context_tag(),
        .num_ctx_destination_lease_tag(), .num_ctx_channels(),
        .num_ctx_plane_elements(), .num_candidate_ctx_ready(1'b0),
        .num_rq_upstream_fault(), .num_mac_ctx_valid(), .num_mac_ctx_ready(1'b0),
        .num_mac_ctx_bias(), .num_mac_in_valid(), .num_mac_in_ready(1'b0),
        .num_mac_in_activation(), .num_mac_in_weight(), .num_mac_in_first(),
        .num_mac_in_last(), .num_mac_in_tag(), .num_mac_out_valid(1'b0),
        .num_mac_out_ready(), .num_mac_out_acc(384'd0),
        .num_mac_out_error(12'd0), .num_mac_out_lane_tag(384'd0),
        .num_mac_out_tag(32'd0), .num_mac_busy(1'b0),
        .num_mac_coherence_fault(1'b0),
        .num_candidate_mac_ctx_ready(1'b0),
        .num_candidate_mac_in_ready(1'b0),
        .num_candidate_mac_out_valid(1'b0),
        .num_conv_rq_req_valid(), .num_conv_rq_req_ready(1'b0),
        .num_conv_rq_candidate_req_ready(1'b0), .num_conv_rq_req_kind(),
        .num_conv_rq_req_transaction_tag(), .num_conv_rq_req_source_tag(),
        .num_conv_rq_req_lane_mask(), .num_conv_rq_req_pixel_index(),
        .num_conv_rq_req_channel_base(), .num_conv_rq_req_acc(),
        .num_conv_rq_req_multiplier(), .num_conv_rq_req_shift(),
        .num_conv_rq_req_relu(), .num_conv_rq_req_source_error(),
        .num_conv_rq_candidate_rsp_valid(1'b0), .num_conv_rq_rsp_valid(1'b0),
        .num_conv_rq_rsp_ready(), .num_conv_rq_rsp_metadata(190'd0),
        .num_conv_rq_rsp_payload(384'd0), .num_conv_rq_rsp_error(12'd0),
        .out_write_valid(), .out_write_ready(1'b0),
        .out_candidate_write_ready(1'b0), .out_write_record(),
        .weight_retire_valid(), .candidate_weight_retire_valid(),
        .weight_retire_ready(1'b0), .weight_retire_record(),
        .done_valid(), .candidate_done_valid(), .done_ready(1'b0),
        .done_record(), .retained_command(ctrl_retained_command),
        .obs_W(ctrl_obs_W), .obs_O(ctrl_obs_O), .obs_local_sticky(),
        .obs_current_code(), .obs_record_origin(), .obs_record_available(),
        .obs_transaction_tag(), .obs_context_tag(), .obs_source_tag(),
        .obs_destination_tag(), .obs_lane_error(),
        .resolved_reference_valid(1'b0), .resolved_reference_available(7'd0),
        .resolved_reference_bundle(512'd0),
        .obs_reference_valid(), .obs_reference_available(),
        .obs_reference_bundle(), .obs_command_valid(),
        .obs_command_config(), .obs_plan_valid(), .obs_plan_record()
    );

    // ------------------------------------------------------------------
    // checks
    // ------------------------------------------------------------------
    task check;
        input cond;
        input [1023:0] msg;
        begin
            checks = checks + 1;
            if (cond !== 1'b1) begin          // an X/Z condition is a failure, never a silent pass
                errors = errors + 1;
                $display("TB_CHECK_FAIL: %0s at %0t", msg, $time);
            end
        end
    endtask

    // A missing vector file must fail loudly (non-zero exit status) instead of
    // letting $readmemh leave the expectation arrays at X.
    task automatic require_file(input string p);
        integer f;
        begin
            f = $fopen(p, "r");
            if (f == 0) begin
                $display("TB_P10_RECORD: FAIL cannot open vector file %0s", p);
                $fatal(1, "TB_P10_RECORD: cannot open vector file");
            end
            $fclose(f);
        end
    endtask

    task reset_dut;
        begin
            rst_n = 1'b0;
            clear = 1'b0;
            soft_reset = 1'b0;
            req_valid = 1'b0;
            req_node = 8'd0;
            req_layer = 8'd0;
            corrupt_mode = 3'd0;
            bp_enable = 1'b0;
            hold_bundle = 1'b0;
            lm_mode = LM_NONE;
            lm_hit = 1'b0;
            repeat (4) @(posedge clk);
            #1;
            bun_cnt = 0;                  // the loader has been idle for three clocks: no handshake in flight
            done_cnt = 0;
            acc_cnt = 0;
            rst_n = 1'b1;
            repeat (2) @(posedge clk);
            #1;
        end
    endtask

    task request_node;
        input [7:0] node;
        input [7:0] layer;
        begin
            while (!req_ready) @(posedge clk);
            req_valid = 1'b1;
            req_node = node;
            req_layer = layer;
            @(posedge clk);
            #1 req_valid = 1'b0;
        end
    endtask

    task wait_done;
        input integer limit;
        integer t;
        begin
            t = 0;
            while (!done_valid && !fault && (t < limit)) begin
                @(posedge clk);
                t = t + 1;
            end
            #1;
            if (t >= limit) begin
                errors = errors + 1;
                $display("TB_TIMEOUT: no done/fault after %0d cycles", limit);
            end
        end
    endtask

    task wait_fault;
        input integer limit;
        integer t;
        begin
            t = 0;
            while (!fault && (t < limit)) begin
                @(posedge clk);
                t = t + 1;
            end
            #1;
            if (t >= limit) begin
                errors = errors + 1;
                $display("TB_TIMEOUT: no fault after %0d cycles", limit);
            end
        end
    endtask

    task compare_node;
        input integer n;
        begin
            check(bundle_cmd == exp_cmd[n], "cmd bit-exact");
            check(bundle_proof == exp_proof[n], "proof bit-exact");
            check(bundle_release == exp_release[n], "release bit-exact");
            check(bundle_desc == exp_desc[n], "desc bit-exact");
            check(bundle_frame == exp_frame[n], "frame bit-exact");
            check(bundle_node == n[7:0], "bundle node id");
            check(bundle_layer == (n % 8), "bundle layer id");
            check(bundle_flags == exp_meta[n][79:72], "bundle flags");
            check(done_node == n[7:0], "done node id");
            check(done_layer == (n % 8), "done layer id");
            check(fault == 1'b0, "no fault after good record");
        end
    endtask

    task run_negative;
        input [2:0] mode;
        input [3:0] kind;
        begin
            reset_dut;
            corrupt_mode = mode;
            request_node(8'd0, 8'd0);
            wait_fault(4000);
            check(fault == 1'b1, "negative test raised fault");
            check(fault_code == 8'h09, "negative test fault code 0x09");
            check(error_kind == kind, "negative test error kind");
            clear = 1'b1;
            @(posedge clk);
            #1 clear = 1'b0;
            @(posedge clk);
            #1;
            check(fault == 1'b0, "clear releases fault");
            corrupt_mode = 3'd0;
        end
    endtask

    task run_adapter_oracle;
        input integer n;
        begin
            adapter_rst_n = 1'b0;
            adapter_setup_valid = 1'b0;
            adapter_proof_valid = 1'b0;
            adapter_done_valid = 1'b0;
            adapter_release_valid = 1'b0;
            adapter_cmd = exp_cmd[n];
            adapter_proof_in = exp_proof[n];
            adapter_release_in = exp_release[n];
            adapter_done_record = make_done_record(exp_cmd[n]);
            repeat (3) @(posedge clk);
            #1 adapter_rst_n = 1'b1;
            @(posedge clk);
            #1;
            adapter_setup_valid = 1'b1;
            adapter_proof_valid = 1'b1;
            @(posedge clk);
            #1;
            check(adapter_obs_W == 1'b0, "parent adapter intrinsic/binding");
            check(adapter_retained_proof == exp_proof[n], "parent retained proof");
            check(adapter_conv_cmd_valid == 1'b1, "parent conv_cmd_valid");
            if (n == 0) begin
                @(posedge clk);
                #1;
                check(adapter_phase == 2'd2, "parent ACTIVE");
                adapter_setup_valid = 1'b0;
                adapter_done_valid = 1'b1;
                @(posedge clk);
                #1;
                check(adapter_obs_O == 1'b0, "parent done record");
                check(adapter_phase == 2'd3, "parent RETENTION");
                adapter_done_valid = 1'b0;
                adapter_release_valid = 1'b1;
                #1;
                check(adapter_release_ready == 1'b1, "parent release ready");
                check(adapter_obs_W == 1'b0, "parent release mirror");
                @(posedge clk);
                #1;
                check(adapter_phase == 2'd0, "parent release accepted");
                adapter_release_valid = 1'b0;
                adapter_proof_valid = 1'b0;
            end else begin
                adapter_setup_valid = 1'b0;
            end
            adapter_rst_n = 1'b0;
        end
    endtask

    task run_controller_oracle;
        input integer n;
        begin
            ctrl_rst_n = 1'b0;
            ctrl_cmd_valid = 1'b0;
            ctrl_cmd = exp_cmd[n];
            repeat (3) @(posedge clk);
            #1 ctrl_rst_n = 1'b1;
            @(posedge clk);
            #1;
            ctrl_cmd_valid = 1'b1;
            #1;
            check(ctrl_cmd_ready == 1'b1, "controller cmd ready");
            check(ctrl_obs_W == 1'b0, "controller intrinsic/binding");
            @(posedge clk);
            #1;
            ctrl_cmd_valid = 1'b0;
            check(ctrl_retained_command == exp_cmd[n], "controller retained command");
            check(ctrl_obs_W == 1'b0, "controller no fault after accept");
            ctrl_rst_n = 1'b0;
        end
    endtask

    // ------------------------------------------------------------------
    // DMA last framing (F-RL-01): `last` must coincide with the final beat of every burst
    // ------------------------------------------------------------------
    localparam integer LAST_WINDOW      = 2600;  // clocks per node: a clean load takes about 1900
    localparam integer LAST_LATENCY_MAX = 40;    // offending beat taken -> fault (one beat's CRC window: 33 clocks)
    integer last_scn;                            // framing scenarios run

    // beats of the DMA request number r after reset (0 header, 1..6 CMD/PROOF/RELEASE/DESC/FRAME/META of the
    // first node; 7..12 the sections of a second node)
    function integer burst_beats;
        input integer r;
        integer s;
        begin
            s = (r >= 7) ? (r - 6) : r;
            case (s)
                0: burst_beats = 16;
                1: burst_beats = 13;
                2: burst_beats = 10;
                3: burst_beats = 11;
                4: burst_beats = 2;
                5: burst_beats = 4;
                default: burst_beats = 1;
            endcase
        end
    endfunction

    task run_last_scenario;
        input integer mode;          // LM_EARLY / LM_MISSING
        input integer req;           // DMA request number carrying the framing error
        input integer beat;          // beat of the early last (LM_EARLY)
        input integer nnodes;        // 1 or 2 node requests back to back
        input [7:0]   node_a;
        input [7:0]   node_b;
        integer t, e0, lat, exp_bun;
        begin
            e0 = errors;
            last_scn = last_scn + 1;
            reset_dut;
            lm_mode = mode;
            lm_req  = req;
            lm_beat = beat;
            request_node(node_a, 8'd1);
            if (nnodes > 1) request_node(node_b, 8'd2);
            t = 0;
            @(posedge clk);
            #1;
            while (!fault && (t < LAST_WINDOW * nnodes)) begin
                @(posedge clk);
                #1;
                t = t + 1;
            end
            lat = cyc_cnt - lm_hit_cyc;
            exp_bun = (req >= (SINGLE_BEAT ? 57 : 7)) ? 1 : 0;
            check(fault == 1'b1, "last framing error raises a fault");
            check(lm_hit == 1'b1, "last framing: the offending beat was taken by the loader");
            check(error_kind == 4'd7, "last framing error is fault kind 7 (protocol), not a DMA timeout");
            check(fault_code == 8'h09, "last framing error: fault code 0x09");
            check((lat >= 0) && (lat <= LAST_LATENCY_MAX),
                  "last framing error is reported within the CRC window of the offending beat");
            check(bundle_valid == 1'b0, "last framing error: no bundle is presented");
            repeat (200) @(posedge clk);
            #1;
            check(fault == 1'b1, "last framing fault is sticky");
            check(bundle_valid == 1'b0, "last framing fault: still no bundle");
            check(bun_cnt == exp_bun, "last framing fault: only the earlier node was delivered");
            check(done_cnt == exp_bun, "last framing fault: only the earlier node completed");
            check(dma_req_cnt == req + 1, "last framing fault: the loader issues no DMA request after the fault");
            clear = 1'b1;
            @(posedge clk);
            #1 clear = 1'b0;
            @(posedge clk);
            #1;
            check(fault == 1'b0, "clear releases the last framing fault");
            if (errors != e0)
                $display("TB_P10_RECORD: INFO failing last scenario #%0d: mode=%0d req=%0d beat=%0d nodes=%0d fault=%0b kind=%0d latency=%0d bundles=%0d dma_requests=%0d",
                         last_scn, mode, req, beat, nnodes, fault, error_kind, lat, bun_cnt, dma_req_cnt);
        end
    endtask

    task run_last_sweeps;
        integer r, b, nb;
        begin
            last_scn = 0;
            // cold first node: early last at every non-final beat, missing last on every final beat
            for (r = 0; r < 7; r = r + 1) begin
                nb = burst_beats(r);
                for (b = 0; b < nb - 1; b = b + 1)
                    run_last_scenario(LM_EARLY, r, b, 1, (r * 13 + b * 5 + 1) % 84, 8'd0);
                run_last_scenario(LM_MISSING, r, nb - 1, 1, (r * 11 + 7) % 84, 8'd0);
            end
            // second node of a back-to-back load (the header is not read again)
            for (r = 7; r < 13; r = r + 1) begin
                nb = burst_beats(r);
                if (nb > 1)
                    run_last_scenario(LM_EARLY, r, (nb - 1) / 2, 2, 8'd21, 8'd22 + r[7:0]);
                run_last_scenario(LM_MISSING, r, nb - 1, 2, 8'd30 + r[7:0], 8'd60);
            end
            $display("TB_P10_RECORD: INFO last framing scenarios run: %0d", last_scn);
        end
    endtask

    // ------------------------------------------------------------------
    // request FIFO credit (F-RL-03)
    // ------------------------------------------------------------------
    integer cm_k, cm_n;
    // one clock of a valid/ready master that offers nodes 10..10+cm_n-1 in order and holds req_valid until accepted
    task offer_step;
        begin
            @(posedge clk);
            if (req_valid && req_ready) begin        // the loader takes request cm_k at this very edge
                cm_k = cm_k + 1;
                #1;
                if (cm_k >= cm_n) begin
                    req_valid = 1'b0;
                end else begin
                    req_node  = 8'd10 + cm_k[7:0];
                    req_layer = cm_k[7:0];
                end
            end
        end
    endtask

    task run_credit_scenario;
        integer t, e0, a_held, i;
        begin
            e0 = errors;
            reset_dut;
            check(req_credit == 3'd4, "credit: 4 after reset");
            hold_bundle = 1'b1;                      // the sequencer does not take the first bundle
            cm_k = 0;
            cm_n = 8;
            req_valid = 1'b1;
            req_node  = 8'd10;
            req_layer = 8'd0;
            for (t = 0; t < 6000; t = t + 1) offer_step;
            #1;
            a_held = acc_cnt;
            check(a_held == 5, "credit: 5 requests accepted while the bundle is held (4 queued + 1 in flight)");
            check(cm_k == a_held, "credit: master and monitor agree on the accepted requests");
            check(req_credit == 3'd0, "credit: exhausted");
            check(req_ready == 1'b0, "credit: req_ready low while the credit is exhausted");
            check(fault == 1'b0, "credit: no fault when the FIFO is full");
            check(bundle_valid == 1'b1 && bun_cnt == 0, "credit: the first bundle is held");
            // the 6th request stays on the bus with req_valid high: it must not be accepted and must not fault
            for (t = 0; t < 2000; t = t + 1) offer_step;
            #1;
            check(req_valid == 1'b1, "credit: the 6th request is still being offered");
            check(acc_cnt == a_held, "credit: a request offered without credit is not accepted");
            check(fault == 1'b0, "credit: a request offered without credit raises no fault");
            check(req_credit == 3'd0, "credit: still exhausted");
            hold_bundle = 1'b0;                      // the sequencer takes the bundles again
            for (t = 0; (t < 40000) && (done_cnt < 8); t = t + 1) offer_step;
            repeat (50) @(posedge clk);
            #1;
            check(acc_cnt == 8, "credit: all 8 requests were accepted");
            check(bun_cnt == 8, "credit: 8 bundles delivered");
            check(done_cnt == 8, "credit: 8 done pulses");
            for (i = 0; i < 8; i = i + 1) begin
                check(bun_log[i] == 8'd10 + i[7:0], "credit: bundles in request order");
                check(done_log[i] == 8'd10 + i[7:0], "credit: done pulses in request order");
            end
            check(req_credit == 3'd4, "credit: back to 4");
            check(busy == 1'b0, "credit: idle at the end");
            check(fault == 1'b0, "credit: no fault at the end");
            if (errors != e0)
                $display("TB_P10_RECORD: INFO failing credit scenario: accepted=%0d held=%0d bundles=%0d done=%0d credit=%0d fault=%0b",
                         acc_cnt, a_held, bun_cnt, done_cnt, req_credit, fault);
        end
    endtask

    // ------------------------------------------------------------------
    // main
    // ------------------------------------------------------------------
    integer n;
    integer t;
    initial begin
        checks = 0;
        errors = 0;
        corrupt_mode = 3'd0;
        bp_enable = 1'b0;
        lfsr = 16'hACE1;
        record_base = RECORD_BASE;
        dma_active = 1'b0;
        dma_addr = 32'd0;
        dma_beats = 16'd0;
        dma_idx = 16'd0;
        dma_data = 256'd0;
        dma_valid = 1'b0;
        dma_last = 1'b0;
        dma_error = 1'b0;
        dma_gap = 4'd0;
        adapter_rst_n = 1'b0;
        adapter_setup_valid = 1'b0;
        adapter_proof_valid = 1'b0;
        adapter_done_valid = 1'b0;
        adapter_release_valid = 1'b0;
        adapter_cmd = 3312'd0;
        adapter_proof_in = 2549'd0;
        adapter_release_in = 2587'd0;
        adapter_done_record = 149'd0;
        ctrl_rst_n = 1'b0;
        ctrl_cmd_valid = 1'b0;
        ctrl_cmd = 3312'd0;
        lm_mode = LM_NONE;
        lm_req = 0;
        lm_beat = 0;
        lm_hit = 1'b0;
        lm_hit_cyc = 0;
        hold_bundle = 1'b0;
        bun_cnt = 0;
        done_cnt = 0;
        acc_cnt = 0;
        dma_req_cnt = 0;
        dma_cur_req = 0;
        last_scn = 0;
        cm_k = 0;
        cm_n = 0;

        if (!$value$plusargs("HEXDIR=%s", hexdir)) begin
            $display("TB_P10_RECORD: FAIL missing +HEXDIR=<dir> (gen_p10_records.py --hex-dir output)");
            $fatal(1, "TB_P10_RECORD: missing +HEXDIR");
        end
        require_file({hexdir, "/bundle.hex256"});
        require_file({hexdir, "/exp_cmd.hex"});
        require_file({hexdir, "/exp_proof.hex"});
        require_file({hexdir, "/exp_release.hex"});
        require_file({hexdir, "/exp_desc.hex"});
        require_file({hexdir, "/exp_frame.hex"});
        require_file({hexdir, "/exp_meta.hex"});
        $readmemh({hexdir, "/bundle.hex256"}, bundle_beats);
        $readmemh({hexdir, "/exp_cmd.hex"}, exp_cmd);
        $readmemh({hexdir, "/exp_proof.hex"}, exp_proof);
        $readmemh({hexdir, "/exp_release.hex"}, exp_release);
        $readmemh({hexdir, "/exp_desc.hex"}, exp_desc);
        $readmemh({hexdir, "/exp_frame.hex"}, exp_frame);
        $readmemh({hexdir, "/exp_meta.hex"}, exp_meta);

        reset_dut;
        check(req_credit == 3'd4, "idle credit is 4");
        check(busy == 1'b0, "idle busy is 0");

        // 1) one record
        bp_enable = 1'b0;
        request_node(8'd0, 8'd0);
        wait_done(SINGLE_BEAT ? 2500 : 2000);
        compare_node(0);
        check(busy == 1'b0, "idle after one record");

        // 2) all 84 records with backpressure
        bp_enable = 1'b1;
        for (n = 0; n < 84; n = n + 1) begin
            request_node(n[7:0], n[7:0] % 8);
            wait_done(8000);
            compare_node(n);
        end
        bp_enable = 1'b0;
        check(fault == 1'b0, "no fault after 84 records");

        // 3) negative tests
        run_negative(3'd1, 4'd1);   // header magic
        run_negative(3'd2, 4'd1);   // header section length / header CRC
        run_negative(3'd3, 4'd4);   // record payload CRC
        run_negative(3'd4, 4'd2);   // DMA error
        reset_dut;
        request_node(8'd84, 8'd0);
        wait_fault(100);
        check(fault == 1'b1, "node 84 rejected");
        check(error_kind == 4'd5, "node 84 error kind");

        // 3b) DMA last framing: early last and missing last on every beat of every burst (F-RL-01)
        if (SINGLE_BEAT) begin
            // Every transfer is final; omit LAST on each transfer of two nodes.
            for (n=0;n<57;n=n+1) run_last_scenario(LM_MISSING,n,0,1,8'd0,8'd1);
            for (n=57;n<98;n=n+1) run_last_scenario(LM_MISSING,n,0,2,8'd0,8'd1);
        end else run_last_sweeps;

        // 3c) request FIFO credit and backpressure (F-RL-03)
        run_credit_scenario;

        // 4) canonical intrinsic / binding oracles
        for (n = 0; n < 84; n = n + 1) begin
            run_adapter_oracle(n);
            run_controller_oracle(n);
        end

        if (errors == 0) begin
            $display("TB_P10_RECORD: PASS checks=%0d errors=%0d", checks, errors);
            $finish;
        end else begin
            $display("TB_P10_RECORD: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_RECORD: %0d check(s) failed", errors);
        end
    end

    initial begin
        #20000000;
        $display("TB_P10_RECORD: FAIL timeout (global)");
        $fatal(1, "TB_P10_RECORD: global timeout");
    end

endmodule
