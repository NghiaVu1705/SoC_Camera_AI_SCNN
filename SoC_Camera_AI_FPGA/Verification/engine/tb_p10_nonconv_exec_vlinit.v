// tb_p10_nonconv_exec_vlinit.v - lean companion of tb_p10_nonconv_exec.v for a Verilator run with RANDOM initial values
// (--x-initial unique, +verilator+rand+reset+2 +verilator+seed+N).  Under Icarus every register starts as X and an
// 'if (X)' silently takes the else branch, so a reliance on an uninitialised data register can stay invisible; with
// random start values such a reliance shows up as a wrong result for some seed.  BLOCK NC, contract S3 'Common' (data
// registers are never reset, only control state).  Same memory model, same vectors (+VECDIR), same fields as the main
// testbench but only the essential flows: power-up job right after reset, 24 datasets on rotating memory profiles,
// two resets in the middle of a job followed by clean jobs.  Verdict 'TB_P10_NCVL: PASS checks=N errors=0'.
`timescale 1ns/1ps
module tb_p10_nonconv_exec_vlinit;
    reg clk = 1'b0;
    always #10 clk = ~clk;
    reg         rst_n = 1'b0, m_rst_n = 1'b0, tb_abort = 1'b0, nc_start = 1'b0, nc_done_ready = 1'b0;
    reg [7:0]   nc_node = 8'd58, nc_c = 8'd96, nc_cin = 8'd96, nc_flags = 8'd2;
    reg [3:0]   nc_op = 4'd3, nc_profile = 4'd5;
    reg [9:0]   nc_h = 10'd1, nc_w = 10'd1, nc_in_h = 10'd6, nc_in_w = 10'd6;
    reg [31:0]  nc_src_a_base = 32'h1000_0000, nc_dst_base = 32'h1000_1000;
    wire        nc_busy, nc_done_valid, nc_fault, nc_progress;
    wire [7:0]  nc_fault_code;
    wire        rq_valid, rd_ready, wq_valid, wq_last;
    wire [31:0] rq_addr, wq_addr, wq_mask;
    wire [7:0]  rq_beats;
    wire [255:0] wq_data;
    wire        m_rq_ready, m_rd_valid, m_rd_last, m_rd_error, m_wq_ready, m_wr_done, m_wr_err;
    wire [255:0] m_rd_data;
    reg  [31:0]  nc_src_b_base = 32'd0, nc_param_w0 = 32'd0, nc_param_w1 = 32'd0;
    reg  [839:0] nc_frame_cfg = 840'd0;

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
        .nc_param_w1(nc_param_w1), .nc_param_w2(32'd0), .nc_param_w3(32'd0), .nc_model(2'd0), .nc_frame_id(16'd0),
        .nc_frame_cfg(nc_frame_cfg),
        .nc_busy(nc_busy), .nc_done_valid(nc_done_valid), .nc_done_ready(nc_done_ready), .nc_fault(nc_fault),
        .nc_fault_code(nc_fault_code), .nc_progress(nc_progress),
        .rq_valid(rq_valid), .rq_ready(m_rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(m_rd_valid), .rd_ready(rd_ready), .rd_data(m_rd_data), .rd_last(m_rd_last), .rd_error(m_rd_error),
        .wq_valid(wq_valid), .wq_ready(m_wq_ready), .wq_addr(wq_addr), .wq_data(wq_data), .wq_mask(wq_mask),
        .wq_last(wq_last), .wr_done(m_wr_done), .wr_err(m_wr_err),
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
    p10_nc_mem_model u_mem (
        .clk(clk), .rst_n(m_rst_n), .abort(tb_abort), .exempt(~rst_n | nc_fault),
        .rq_valid(rq_valid), .rq_ready(m_rq_ready), .rq_addr(rq_addr), .rq_beats(rq_beats),
        .rd_valid(m_rd_valid), .rd_ready(rd_ready), .rd_data(m_rd_data), .rd_last(m_rd_last), .rd_error(m_rd_error),
        .wq_valid(wq_valid), .wq_ready(m_wq_ready), .wq_addr(wq_addr), .wq_data(wq_data), .wq_mask(wq_mask),
        .wq_last(wq_last), .wr_done(m_wr_done), .wr_err(m_wr_err)
    );

    localparam integer ND = 28;
    reg [255:0] data_in  [0:200*108-1];
    reg [255:0] data_exp [0:200*3-1];
    reg [31:0]  cfg [0:31];
    string      vecdir;
    integer     checks, errors, cyc, i, b, d, w, rr;
    reg [31:0]  seed;
    reg [255:0] g, e;

    always @(posedge clk) cyc <= cyc + 1;

    task tick;
        begin
            @(posedge clk);
            #1;
        end
    endtask

    task prof;
        input integer p;
        begin
            u_mem.set_ideal;
            u_mem.rs = 32'h1357_9BDF + p;
            case (p % 4)
                1: begin u_mem.k_lat_min = 11; u_mem.k_lat_max = 11; u_mem.k_ack_min = 11; u_mem.k_ack_max = 11; end
                2: begin u_mem.k_rq_pct = 192; u_mem.k_lat_max = 16; u_mem.k_gap_pct = 64; u_mem.k_wq_pct = 192;
                         u_mem.k_ack_min = 1; u_mem.k_ack_max = 16; u_mem.k_junk = 1; end
                3: begin u_mem.k_rq_pct = 64; u_mem.k_lat_max = 40; u_mem.k_gap_pct = 128; u_mem.k_wq_pct = 48;
                         u_mem.k_ack_min = 1; u_mem.k_ack_max = 60; u_mem.k_junk = 1; end
                default: begin end
            endcase
        end
    endtask

    task load_job;
        input integer dd;
        begin
            for (b = 0; b < 108; b = b + 1) u_mem.mem[b] = data_in[dd * 108 + b];
            for (b = 0; b < 3; b = b + 1) u_mem.mem[128 + b] = ~data_exp[dd * 3 + b];
            u_mem.exp_rd_base = 32'h1000_0000; u_mem.exp_rd_nbeats = 108;
            u_mem.exp_wr_base = 32'h1000_1000; u_mem.exp_wr_nbytes = 96; u_mem.chk_en = 1'b1;
            u_mem.clr_job;
        end
    endtask

    task start_job;
        begin
            nc_start = 1'b1; tick; nc_start = 1'b0;
        end
    endtask

    task do_reset;
        input integer len;
        integer k;
        begin
            rst_n = 1'b0; tb_abort = 1'b1;
            for (k = 0; k < len; k = k + 1) tick;
            rst_n = 1'b1; tb_abort = 1'b0; tick; tick;
            checks = checks + 1;
            if (nc_busy !== 1'b0 || nc_fault !== 1'b0 || nc_done_valid !== 1'b0) begin
                errors = errors + 1; $display("TB_P10_NCVL: executor not idle after reset");
            end
        end
    endtask

    task run_job;
        input integer dd;
        input integer p;
        begin
            prof(p);
            load_job(dd);
            w = 0;
            while (nc_busy !== 1'b0 && w < 100) begin tick; w = w + 1; end
            start_job;
            w = 0;
            while (nc_done_valid !== 1'b1 && nc_fault !== 1'b1 && w < 6000) begin tick; w = w + 1; end
            checks = checks + 1;
            if (nc_fault === 1'b1 || nc_done_valid !== 1'b1) begin
                errors = errors + 1;
                $display("TB_P10_NCVL: job data=%0d prof=%0d: fault=%b code=0x%02h done=%b after %0d cycles", dd, p,
                         nc_fault, nc_fault_code, nc_done_valid, w);
                do_reset(8);
            end else begin
                for (b = 0; b < 3; b = b + 1) begin
                    g = u_mem.mem[128 + b]; e = data_exp[dd * 3 + b];
                    checks = checks + 1;
                    if (g !== e) begin
                        errors = errors + 1;
                        $display("TB_P10_NCVL: job data=%0d prof=%0d: result beat %0d differs (got %h exp %h)", dd, p, b, g, e);
                    end
                end
                checks = checks + 1;
                if (u_mem.err_rdreq + u_mem.err_rdcov + u_mem.err_wrreq + u_mem.err_wrcov + u_mem.err_x + u_mem.err_stab +
                    u_mem.err_win != 0) begin
                    errors = errors + 1; $display("TB_P10_NCVL: job data=%0d: DDR protocol error counted by the model", dd);
                end
                nc_done_ready = 1'b1; tick; nc_done_ready = 1'b0;
                w = 0;
                while (nc_busy !== 1'b0 && w < 20) begin tick; w = w + 1; end
                checks = checks + 1;
                if (nc_busy !== 1'b0) begin errors = errors + 1; $display("TB_P10_NCVL: busy stuck after the pop"); end
            end
        end
    endtask

    initial begin
        checks = 0; errors = 0; cyc = 0;
        if (!$value$plusargs("VECDIR=%s", vecdir)) begin
            $display("TB_P10_NCVL: FAIL missing +VECDIR"); $fatal(1, "TB_P10_NCVL: FAIL");
        end
        $readmemh({vecdir, "/nc_cfg.hex"}, cfg);
        $readmemh({vecdir, "/nc_in.hex256"}, data_in);
        $readmemh({vecdir, "/nc_exp.hex256"}, data_exp);
        if (cfg[31] !== 32'hC0DE0A01 || cfg[0] < ND) begin
            $display("TB_P10_NCVL: FAIL vector files missing or too small"); $fatal(1, "TB_P10_NCVL: FAIL");
        end
        nc_src_a_base = cfg[2]; nc_dst_base = cfg[3];
        if (cfg[2] != 32'h1000_0000 || cfg[3] != 32'h1000_1000) begin
            $display("TB_P10_NCVL: FAIL unexpected real addresses src=%h dst=%h", cfg[2], cfg[3]);
            $fatal(1, "TB_P10_NCVL: FAIL");
        end
        #5;
        // proof that the start values are random under Verilator (X under Icarus): outputs before the first reset edge
        $display("TB_P10_NCVL: INFO pre-reset outputs busy=%b done=%b fault=%b code=%h progress=%b rq_valid=%b wq_valid=%b rd_ready=%b",
                 nc_busy, nc_done_valid, nc_fault, nc_fault_code, nc_progress, rq_valid, wq_valid, rd_ready);
        u_mem.win_base = 32'h1000_0000;
        for (i = 0; i < 16; i = i + 1) tick;
        m_rst_n = 1'b1; rst_n = 1'b1;
        for (i = 0; i < 6; i = i + 1) tick;
        for (d = 0; d < ND; d = d + 1) run_job(d, d);
        // dp reset in the middle of a job (random garbage left in the data registers), then clean jobs
        for (rr = 0; rr < 6; rr = rr + 1) begin
            prof(rr + 1); load_job(rr);
            start_job;
            for (i = 0; i < 40 + 37 * rr; i = i + 1) tick;
            do_reset(8);
            run_job(rr + 2, rr);
        end
        $display("TB_P10_NCVL: INFO %0d cycles", cyc);
        if (errors == 0) $display("TB_P10_NCVL: PASS checks=%0d errors=0", checks);
        else begin
            $display("TB_P10_NCVL: FAIL checks=%0d errors=%0d", checks, errors);
            $fatal(1, "TB_P10_NCVL: FAIL");
        end
        $finish;
    end
endmodule
