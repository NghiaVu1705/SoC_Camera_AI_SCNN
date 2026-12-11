// tb_p10_lif_exec.v - Standalone DV testbench for eits_p10_lif_exec + u_nd + prim_sim (VM-19).
// Verifies:
//   1. Cold frame (coarse/case00): 5760 vectors, 368B cfg load from 0x1026_E140, 7680B S1 output bit-exact
//   2. Warm frame (coarse/warm_chain/frame1): state continuity across frames without reset, 7680B S1 bit-exact
//   3. Post-reset cold frame (coarse/case01): dp_rst_n clears warm state -> matches cold case01 bit-exact
//   4. Mid-job dp_rst_n abort & clean recovery
//   5. Faults: shape/op (0x02), DMA rd_error (0x07), start-while-busy (0x0B)
`timescale 1ns/1ps

module tb_p10_lif_exec;
    GSR GSR(.GSRI(1'b1));

    reg clk = 1'b0;
    always #5 clk = ~clk;

    integer cyc = 0;
    always @(posedge clk) cyc <= cyc + 1;

    integer nchk = 0, nerr = 0;
    task chk;
        input cond;
        input [8*64-1:0] msg;
        begin
            nchk = nchk + 1;
            if (!cond) begin
                nerr = nerr + 1;
                $display("TB_P10_LIF_EXEC: FAIL @cyc=%0d: %0s", cyc, msg);
                if (nerr >= 16) begin
                    $display("TB_P10_LIF_EXEC: FAIL checks=%0d errors=%0d", nchk, nerr);
                    $fatal(1);
                end
            end
        end
    endtask

    reg rst_n, m_rst_n, tb_abort;
    reg lif_start, nc_state_valid, lif_done_ready;
    reg [7:0]  nc_node, nc_flags, nc_c, nc_cin;
    reg [3:0]  nc_op, nc_profile;
    reg [9:0]  nc_h, nc_w, nc_in_h, nc_in_w;
    reg [31:0] nc_src_a_base, nc_dst_base;
    reg [1:0]  nc_model;
    reg [15:0] nc_frame_id;
    reg [839:0] nc_frame_cfg;

    wire lif_busy, lif_done_valid, lif_fault, lif_progress, cf_lif_fault;
    wire [7:0] lif_fault_code;

    wire rq_valid, rq_ready, rd_valid, rd_ready, rd_last, rd_error;
    wire [31:0] rq_addr;
    wire [7:0] rq_beats;
    wire [255:0] rd_data;

    wire wq_valid, wq_ready, wq_last, wr_done, wr_err;
    wire [31:0] wq_addr, wq_mask;
    wire [255:0] wq_data;

    // u_nd signals
    wire nd_owner_cmd_valid, nd_owner_cmd_ready, nd_owner_cmd_registry_valid, nd_owner_cmd_quiescent;
    wire nd_owner_cmd_reference_valid;
    wire [1:0] nd_owner_cmd_op, nd_owner_cmd_producer;
    wire [63:0] nd_owner_cmd_numeric_lease, nd_owner_cmd_job;
    wire [31:0] nd_owner_cmd_tag;
    wire [511:0] nd_owner_cmd_reference_bundle;
    wire [6:0] nd_owner_cmd_reference_available;
    wire lif_join_drained;
    wire nd_ctx_valid, nd_ctx_ready;
    wire [1:0] nd_ctx_producer;
    wire [31:0] nd_ctx_context_tag, nd_ctx_destination_lease_tag;
    wire [7:0] nd_ctx_channels;
    wire [15:0] nd_ctx_plane_elements;
    wire [2:0] nd_rq_credits_used;
    wire nd_rq_fault, nd_rq_coh_fault;
    wire nd_pub_ctx_valid;
    wire [1:0] nd_pub_ctx_producer;
    wire [31:0] nd_pub_context_tag, nd_pub_destination_tag;
    wire [7:0] nd_pub_channels;
    wire [15:0] nd_pub_plane;
    wire lif_rq_req_valid, lif_rq_req_ready;
    wire [1:0] lif_rq_req_kind;
    wire [31:0] lif_rq_req_transaction_tag, lif_rq_req_source_tag;
    wire [11:0] lif_rq_req_lane_mask;
    wire [15:0] lif_rq_req_pixel_index;
    wire [7:0] lif_rq_req_channel_base;
    wire [383:0] lif_rq_req_acc;
    wire [287:0] lif_rq_req_multiplier;
    wire [71:0] lif_rq_req_shift;
    wire [11:0] lif_rq_req_relu, lif_rq_req_source_error;
    wire lif_rq_rsp_valid, lif_rq_rsp_ready;
    wire [189:0] lif_rq_rsp_metadata;
    wire [383:0] lif_rq_rsp_payload;
    wire [11:0] lif_rq_rsp_error;

    // Remap 0x1026_E140 LIF cfg -> 0x100F_0000 and 0x1040_0000..0x1043_FFFF LIF shadow -> 0x1018_0000..0x101B_FFFF
    wire is_cfg_req = (rq_addr == 32'h1026_E140);
    wire is_lif_rd  = (rq_addr >= 32'h1040_0000) && (rq_addr < 32'h1044_0000);
    wire is_lif_wr  = (wq_addr >= 32'h1040_0000) && (wq_addr < 32'h1044_0000);
    wire [31:0] mem_rq_addr = is_cfg_req ? 32'h100F_0000 :
                              (is_lif_rd ? (32'h1018_0000 | (rq_addr & 32'h0003_FFFF)) : rq_addr);
    wire [31:0] mem_wq_addr = is_lif_wr ? (32'h1018_0000 | (wq_addr & 32'h0003_FFFF)) : wq_addr;
    integer cfg_rd_cnt;
    always @(posedge clk) begin
        if (!rst_n) cfg_rd_cnt <= 0;
        else if (rq_valid && rq_ready && is_cfg_req) cfg_rd_cnt <= cfg_rd_cnt + 1;
    end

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
        .conv_join_drained(1'b1), .add_join_drained(1'b1), .lif_join_drained(lif_join_drained),
        .ctx_valid(nd_ctx_valid), .ctx_ready(nd_ctx_ready),
        .ctx_producer(nd_ctx_producer), .ctx_context_tag(nd_ctx_context_tag),
        .ctx_destination_lease_tag(nd_ctx_destination_lease_tag),
        .ctx_channels(nd_ctx_channels), .ctx_plane_elements(nd_ctx_plane_elements),
        .candidate_ctx_ready(), .rq_upstream_fault(1'b0),
        .owner_valid(), .owner_producer(), .owner_numeric_lease(), .owner_job(),
        .owner_command_tag(), .owner_reference_bundle(), .owner_reference_available(), .owner_reference_valid(),
        .published_ctx_valid(nd_pub_ctx_valid), .published_ctx_producer(nd_pub_ctx_producer),
        .published_context_tag(nd_pub_context_tag), .published_destination_lease_tag(nd_pub_destination_tag),
        .published_channels(nd_pub_channels), .published_plane_elements(nd_pub_plane),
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
        .add_rq_req_valid(1'b0), .add_rq_req_ready(), .add_rq_candidate_req_ready(),
        .add_rq_req_kind(2'd0), .add_rq_req_transaction_tag(32'd0), .add_rq_req_source_tag(32'd0),
        .add_rq_req_lane_mask(12'd0), .add_rq_req_pixel_index(16'd0), .add_rq_req_channel_base(8'd0),
        .add_rq_req_acc(384'd0), .add_rq_req_multiplier(288'd0), .add_rq_req_shift(72'd0),
        .add_rq_req_relu(12'd0), .add_rq_req_source_error(12'd0),
        .add_rq_candidate_rsp_valid(), .add_rq_rsp_valid(), .add_rq_rsp_ready(1'b0),
        .add_rq_rsp_metadata(), .add_rq_rsp_payload(), .add_rq_rsp_error(),
        .lif_rq_req_valid(lif_rq_req_valid), .lif_rq_req_ready(lif_rq_req_ready), .lif_rq_candidate_req_ready(),
        .lif_rq_req_kind(lif_rq_req_kind), .lif_rq_req_transaction_tag(lif_rq_req_transaction_tag),
        .lif_rq_req_source_tag(lif_rq_req_source_tag), .lif_rq_req_lane_mask(lif_rq_req_lane_mask),
        .lif_rq_req_pixel_index(lif_rq_req_pixel_index), .lif_rq_req_channel_base(lif_rq_req_channel_base),
        .lif_rq_req_acc(lif_rq_req_acc), .lif_rq_req_multiplier(lif_rq_req_multiplier),
        .lif_rq_req_shift(lif_rq_req_shift), .lif_rq_req_relu(lif_rq_req_relu),
        .lif_rq_req_source_error(lif_rq_req_source_error),
        .lif_rq_candidate_rsp_valid(), .lif_rq_rsp_valid(lif_rq_rsp_valid), .lif_rq_rsp_ready(lif_rq_rsp_ready),
        .lif_rq_rsp_metadata(lif_rq_rsp_metadata), .lif_rq_rsp_payload(lif_rq_rsp_payload), .lif_rq_rsp_error(lif_rq_rsp_error),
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

    eits_p10_lif_exec #(.DMA_TIMEOUT(1024), .MAX_WR_OUT(3)) u_dut (
        .clk(clk), .rst_n(rst_n),
        .guard_failed(1'b0), .guard_kill(1'b0),
        .lif_start(lif_start), .nc_node(nc_node), .nc_op(nc_op), .nc_profile(nc_profile),
        .nc_flags(nc_flags), .nc_c(nc_c), .nc_h(nc_h), .nc_w(nc_w),
        .nc_cin(nc_cin), .nc_in_h(nc_in_h), .nc_in_w(nc_in_w),
        .nc_src_a_base(nc_src_a_base), .nc_dst_base(nc_dst_base),
        .nc_model(nc_model), .nc_frame_id(nc_frame_id), .nc_frame_cfg(nc_frame_cfg),
        .nc_state_valid(nc_state_valid),
        .lif_busy(lif_busy), .lif_done_valid(lif_done_valid), .lif_done_ready(lif_done_ready),
        .lif_fault(lif_fault), .lif_fault_code(lif_fault_code), .lif_progress(lif_progress), .cf_lif_fault(cf_lif_fault),
        .rq_valid(rq_valid), .rq_ready(rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data), .rd_last(rd_last), .rd_error(rd_error),
        .wq_valid(wq_valid), .wq_ready(wq_ready), .wq_addr(wq_addr), .wq_data(wq_data),
        .wq_mask(wq_mask), .wq_last(wq_last), .wr_done(wr_done), .wr_err(wr_err),
        .nd_owner_cmd_valid(nd_owner_cmd_valid), .nd_owner_cmd_ready(nd_owner_cmd_ready),
        .nd_owner_cmd_op(nd_owner_cmd_op), .nd_owner_cmd_producer(nd_owner_cmd_producer),
        .nd_owner_cmd_numeric_lease(nd_owner_cmd_numeric_lease), .nd_owner_cmd_job(nd_owner_cmd_job),
        .nd_owner_cmd_tag(nd_owner_cmd_tag), .nd_owner_cmd_registry_valid(nd_owner_cmd_registry_valid),
        .nd_owner_cmd_quiescent(nd_owner_cmd_quiescent),
        .nd_owner_cmd_reference_bundle(nd_owner_cmd_reference_bundle),
        .nd_owner_cmd_reference_available(nd_owner_cmd_reference_available),
        .nd_owner_cmd_reference_valid(nd_owner_cmd_reference_valid),
        .lif_join_drained(lif_join_drained),
        .nd_ctx_valid(nd_ctx_valid), .nd_ctx_ready(nd_ctx_ready),
        .nd_ctx_producer(nd_ctx_producer), .nd_ctx_context_tag(nd_ctx_context_tag),
        .nd_ctx_destination_lease_tag(nd_ctx_destination_lease_tag),
        .nd_ctx_channels(nd_ctx_channels), .nd_ctx_plane_elements(nd_ctx_plane_elements),
        .nd_rq_credits_used(nd_rq_credits_used), .nd_rq_fault(nd_rq_fault), .nd_rq_coh_fault(nd_rq_coh_fault),
        .nd_pub_ctx_valid(nd_pub_ctx_valid), .nd_pub_ctx_producer(nd_pub_ctx_producer),
        .nd_pub_context_tag(nd_pub_context_tag), .nd_pub_destination_tag(nd_pub_destination_tag),
        .nd_pub_channels(nd_pub_channels), .nd_pub_plane(nd_pub_plane),
        .lif_rq_req_valid(lif_rq_req_valid), .lif_rq_req_ready(lif_rq_req_ready),
        .lif_rq_req_kind(lif_rq_req_kind), .lif_rq_req_transaction_tag(lif_rq_req_transaction_tag),
        .lif_rq_req_source_tag(lif_rq_req_source_tag), .lif_rq_req_lane_mask(lif_rq_req_lane_mask),
        .lif_rq_req_pixel_index(lif_rq_req_pixel_index), .lif_rq_req_channel_base(lif_rq_req_channel_base),
        .lif_rq_req_acc(lif_rq_req_acc), .lif_rq_req_multiplier(lif_rq_req_multiplier),
        .lif_rq_req_shift(lif_rq_req_shift), .lif_rq_req_relu(lif_rq_req_relu),
        .lif_rq_req_source_error(lif_rq_req_source_error),
        .lif_rq_rsp_valid(lif_rq_rsp_valid), .lif_rq_rsp_ready(lif_rq_rsp_ready),
        .lif_rq_rsp_metadata(lif_rq_rsp_metadata), .lif_rq_rsp_payload(lif_rq_rsp_payload), .lif_rq_rsp_error(lif_rq_rsp_error)
    );

    p10_nc_mem_model #(.WIN_BEATS(65536)) u_mem (
        .clk(clk), .rst_n(m_rst_n), .abort(tb_abort), .exempt(1'b1),
        .rq_valid(rq_valid), .rq_ready(rq_ready), .rq_addr(mem_rq_addr), .rq_beats(rq_beats),
        .rd_valid(rd_valid), .rd_ready(rd_ready), .rd_data(rd_data), .rd_last(rd_last), .rd_error(rd_error),
        .wq_valid(wq_valid), .wq_ready(wq_ready), .wq_addr(mem_wq_addr), .wq_data(wq_data),
        .wq_mask(wq_mask), .wq_last(wq_last), .wr_done(wr_done), .wr_err(wr_err)
    );

    reg [255:0] cfg_beats [0:11];
    reg [255:0] vec_in  [0:1919];
    reg [255:0] vec_exp [0:239];
    reg [8*512-1:0] vecdir;

    task tick; begin @(posedge clk); #1; end endtask
    task ticks; input integer n; integer k; begin for (k = 0; k < n; k = k + 1) tick; end endtask

    task set_defaults;
        input integer tag_id;
        begin
            nc_node = 8'd9; nc_op = 4'd2; nc_profile = 4'd0; nc_flags = 8'd0;
            nc_c = 8'd64; nc_h = 10'd24; nc_w = 10'd40;
            nc_cin = 8'd64; nc_in_h = 10'd24; nc_in_w = 10'd40;
            nc_src_a_base = 32'h1000_0000; nc_dst_base = 32'h1004_0000;
            nc_model = 2'd0; nc_frame_id = tag_id[15:0];
            nc_frame_cfg = 840'd0;
            nc_frame_cfg[31:0]    = 32'h0100_0000 + tag_id * 32'd10000;
            nc_frame_cfg[95:32]   = 64'hABCD_0000_0000_0001 + tag_id;
            nc_frame_cfg[159:96]  = 64'h0000_0000_0000_0100 + tag_id;
            nc_frame_cfg[191:160] = 32'h5000_0000 + tag_id;
            nc_frame_cfg[223:192] = 32'h2000_0000 + tag_id * 32'd2;
            nc_frame_cfg[255:224] = 32'h3000_0000 + tag_id;
            nc_frame_cfg[287:256] = 32'h4000_0000 + tag_id;
            nc_frame_cfg[319:288] = 32'h6000_0000 + tag_id * 32'd4096;
            nc_frame_cfg[415:320] = 96'd1;
            nc_frame_cfg[479:416] = nc_frame_cfg[159:96];
            nc_frame_cfg[671:608] = nc_frame_cfg[95:32];
            nc_frame_cfg[767:672] = 96'd1;
            nc_frame_cfg[799:768] = nc_frame_cfg[191:160];
            nc_frame_cfg[838:832] = 7'h77;
            nc_frame_cfg[839]     = 1'b1;
        end
    endtask

    task load_case;
        input integer cid;
        input integer tag_id;
        input warm_flag;
        integer bi;
        begin
            set_defaults(tag_id);
            nc_state_valid = warm_flag;
            if (cid == 0) begin
                $readmemh({vecdir, "/lif_case00_in.hex256"}, vec_in);
                $readmemh({vecdir, "/lif_case00_exp.hex256"}, vec_exp);
            end else if (cid == 1) begin
                $readmemh({vecdir, "/lif_warm1_in.hex256"}, vec_in);
                $readmemh({vecdir, "/lif_warm1_exp.hex256"}, vec_exp);
            end else begin
                $readmemh({vecdir, "/lif_case01_in.hex256"}, vec_in);
                $readmemh({vecdir, "/lif_case01_exp.hex256"}, vec_exp);
            end
            u_mem.win_base = 32'h1000_0000;
            for (bi = 0; bi < 12; bi = bi + 1) u_mem.mem[(32'h0F0000 >> 5) + bi] = cfg_beats[bi];
            for (bi = 0; bi < 1920; bi = bi + 1) u_mem.mem[bi] = vec_in[bi];
            for (bi = 0; bi < 256; bi = bi + 1) u_mem.mem[(32'h040000 >> 5) + bi] = {8{32'hA5A5_A5A5}};
        end
    endtask

    task run_lif_job;
        input [8*64-1:0] label;
        input integer prof_mode;
        integer wait_c, bi;
        reg [255:0] got, exp;
        begin
            u_mem.set_ideal;
            if (prof_mode == 1) begin
                u_mem.k_lat_min = 12; u_mem.k_lat_max = 12; u_mem.k_ack_min = 12; u_mem.k_ack_max = 12;
            end else if (prof_mode == 2) begin
                u_mem.k_rq_pct = 192; u_mem.k_lat_min = 1; u_mem.k_lat_max = 6; u_mem.k_gap_pct = 48;
                u_mem.k_wq_pct = 192; u_mem.k_ack_min = 1; u_mem.k_ack_max = 6; u_mem.k_junk = 1;
            end
            u_mem.chk_en = 1'b0;
            u_mem.clr_job;

            lif_start = 1'b1; tick; lif_start = 1'b0;
            // Scramble inputs on next cycle to verify capture-on-start
            nc_op = 4'hF; nc_src_a_base = 32'hDEAD_BEEF; nc_dst_base = 32'hBAD0_0000;
            wait_c = 0;
            while (!lif_done_valid && !lif_fault && wait_c < 400000) begin tick; wait_c = wait_c + 1; end
            if (lif_fault) begin
                $display("TB_P10_LIF_EXEC: FAULT %0s code=0x%02x st=%0d jn=%0d sp=%0d jn_diag=%0d sp_diag=%0d",
                         label, lif_fault_code, u_dut.state_q, u_dut.jn_fault_w, u_dut.sp_fault_w,
                         u_dut.u_lif_join.diagnostic_code, u_dut.u_spike_store.diagnostic_code);
            end
            chk(lif_done_valid === 1'b1 && lif_fault === 1'b0, {label, " completed without fault"});
            chk(lif_busy === 1'b1, {label, " busy stays high until done_ready"});
            lif_done_ready = 1'b1; tick; lif_done_ready = 1'b0;
            ticks(2);
            chk(lif_busy === 1'b0 && lif_done_valid === 1'b0, {label, " returns idle after done_ready"});

            for (bi = 0; bi < 240; bi = bi + 1) begin
                got = u_mem.mem[(32'h040000 >> 5) + bi];
                exp = vec_exp[bi];
                if (got !== exp) begin
                    $display("TB_P10_LIF_EXEC: %0s mismatch beat %0d got=%064x exp=%064x", label, bi, got, exp);
                    chk(1'b0, {label, " packed S1 output mismatch"});
                    bi = 240;
                end
            end
            chk(u_mem.mem[(32'h040000 >> 5) + 240] === {8{32'hA5A5_A5A5}}, {label, " no over-write past 7680B"});
            $display("TB_P10_LIF_EXEC: %0s cyc=%0d cfgrd=%0d PASS", label, wait_c, cfg_rd_cnt);
        end
    endtask

    integer wait_f;
    initial begin
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_LIF_EXEC: FAIL missing +VECDIR");
            $fatal(1);
        end
        $readmemh({vecdir, "/lif_cfg.hex256"}, cfg_beats);
        rst_n = 1'b0; m_rst_n = 1'b0; tb_abort = 1'b0;
        lif_start = 1'b0; lif_done_ready = 1'b0; nc_state_valid = 1'b0;
        set_defaults(0);
        ticks(6);
        rst_n = 1'b1; m_rst_n = 1'b1;
        ticks(4);
        chk(!lif_busy && !lif_done_valid && !lif_fault, "idle after reset");

        // 1. Frame 0 cold (coarse/case00, S6 timing)
        load_case(0, 1, 1'b0);
        run_lif_job("case00_cold", 1);
        chk(cfg_rd_cnt == 1, "cfg read once on first job");

        // 2. Frame 1 warm (coarse/warm_chain/frame1, random backpressure)
        load_case(1, 2, 1'b1);
        run_lif_job("warm_frame1", 2);
        chk(cfg_rd_cnt == 1, "cfg cached on warm job (no re-read)");

        // 3. Reset clears warm state -> coarse/case01 cold matches case01 cold golden
        rst_n = 1'b0; m_rst_n = 1'b0; ticks(4); rst_n = 1'b1; m_rst_n = 1'b1; ticks(4);
        chk(cfg_rd_cnt == 0, "cfg_rd_cnt reset");
        load_case(2, 3, 1'b0);
        run_lif_job("case01_post_rst_cold", 0);
        chk(cfg_rd_cnt == 1, "cfg re-read after reset");

        // 4. Mid-job abort/reset recovery
        load_case(0, 4, 1'b0);
        u_mem.set_ideal; u_mem.clr_job;
        lif_start = 1'b1; tick; lif_start = 1'b0;
        ticks(2000);
        chk(lif_busy === 1'b1, "busy mid-job before abort");
        rst_n = 1'b0; m_rst_n = 1'b0; tb_abort = 1'b1; ticks(5);
        rst_n = 1'b1; m_rst_n = 1'b1; tb_abort = 1'b0; ticks(4);
        load_case(0, 5, 1'b0);
        run_lif_job("case00_post_abort", 0);

        // 5a. Fault 0x02 shape
        rst_n = 1'b0; m_rst_n = 1'b0; ticks(3); rst_n = 1'b1; m_rst_n = 1'b1; ticks(3);
        set_defaults(6); nc_c = 8'd65;
        lif_start = 1'b1; tick; lif_start = 1'b0;
        ticks(3);
        chk(lif_fault && lif_fault_code == 8'h02 && !cf_lif_fault, "shape fault 0x02");

        // 5b. Fault 0x07 rd_error
        rst_n = 1'b0; m_rst_n = 1'b0; ticks(3); rst_n = 1'b1; m_rst_n = 1'b1; ticks(3);
        load_case(0, 7, 1'b0);
        u_mem.set_ideal; u_mem.k_err_req = 0; u_mem.k_err_mode = 0; u_mem.clr_job;
        lif_start = 1'b1; tick; lif_start = 1'b0;
        wait_f = 0; while (!lif_fault && wait_f < 20000) begin tick; wait_f = wait_f + 1; end
        chk(lif_fault && lif_fault_code == 8'h07, "DMA rd_error fault 0x07");

        // 5c. Fault 0x0B start while busy
        rst_n = 1'b0; m_rst_n = 1'b0; ticks(3); rst_n = 1'b1; m_rst_n = 1'b1; ticks(3);
        load_case(0, 8, 1'b0);
        u_mem.set_ideal; u_mem.clr_job;
        lif_start = 1'b1; tick; lif_start = 1'b0;
        ticks(50);
        lif_start = 1'b1; tick; lif_start = 1'b0;
        ticks(3);
        chk(lif_fault && lif_fault_code == 8'h0B, "start-while-busy fault 0x0B");

        if (nerr == 0) begin
            $display("TB_P10_LIF_EXEC: PASS checks=%0d errors=0", nchk);
            $finish;
        end else begin
            $display("TB_P10_LIF_EXEC: FAIL checks=%0d errors=%0d", nchk, nerr);
            $fatal(1);
        end
    end
endmodule
