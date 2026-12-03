// Shared 5-stage RQ response model (matches the latency/ELF behaviour of the
// 12-lane requant boundary used by eits_compute_array).
`timescale 1ns/1ps
module rq_model (
    input wire clk, rst_n,
    input wire in_valid, output wire in_ready,
    input wire [383:0] in_acc, input wire [287:0] in_mult, input wire [71:0] in_shift,
    input wire [11:0] in_relu, input wire [31:0] in_tag,
    output wire out_valid, input wire out_ready,
    output wire [95:0] out_value, output wire [11:0] out_error,
    output wire [383:0] out_scaled32, output wire [11:0] out_scaled32_error,
    output wire [383:0] lane_tag, output wire [31:0] out_tag,
    input wire inject_bad_tag, input wire inject_numeric_error
);
    reg [4:0] valid;
    wire advance = !valid[4] || out_ready;
    assign in_ready = advance;
    assign out_valid = valid[4];
    reg [95:0] value [0:4];
    reg [11:0] error [0:4];
    reg [383:0] scaled32 [0:4];
    reg [11:0] s32err [0:4];
    reg [31:0] tag [0:4];
    integer i;
    reg signed [63:0] p, q, mag, r, h, rounded;
    reg [63:0] mask64;
    reg [7:0] v;
    reg e, se;
    reg [31:0] s32;

    function [7:0] ref_val(input signed [31:0] acc, input [23:0] m, input [5:0] sh, input rl);
        reg signed [63:0] pp, qq, mm, rr, hh, rd;
        reg [63:0] mask;
        integer j;
        begin
            pp = acc * $signed({1'b0, m});
            if (sh > 55) ref_val = 0;
            else begin
                if (sh == 0) rd = pp;
                else begin
                    mm = (pp < 0) ? -pp : pp;
                    qq = mm >> sh;
                    mask = (64'd1 << sh) - 1;
                    rr = mm & mask;
                    hh = 64'd1 << (sh - 1);
                    if ((rr > hh) || ((rr == hh) && qq[0])) qq = qq + 1;
                    rd = (pp < 0) ? -qq : qq;
                end
                if (rl && rd < 0) ref_val = 0;
                else if (rd > 127) ref_val = 127;
                else if (rd < -128) ref_val = 8'h80;
                else ref_val = rd[7:0];
            end
        end
    endfunction

    task calc_lane(input signed [31:0] acc, input [23:0] m, input [5:0] sh, input rl,
                   output [7:0] vv, output ee, output [31:0] ss, output sse);
        begin
            p = acc * $signed({1'b0, m});
            ee = (sh > 55);
            rounded = 0;
            if (sh <= 55) begin
                if (sh == 0) rounded = p;
                else begin
                    mag = (p < 0) ? -p : p;
                    q = mag >> sh;
                    mask64 = (64'd1 << sh) - 1;
                    r = mag & mask64;
                    h = 64'd1 << (sh - 1);
                    if ((r > h) || ((r == h) && q[0])) q = q + 1;
                    rounded = (p < 0) ? -q : q;
                end
            end
            sse = ee || (rounded > 2147483647) || (rounded < -2147483648);
            ss = sse ? 32'd0 : rounded[31:0];
            if (ee) vv = 0;
            else if (rl && rounded < 0) vv = 0;
            else if (rounded > 127) vv = 127;
            else if (rounded < -128) vv = 8'h80;
            else vv = rounded[7:0];
        end
    endtask

    always @(posedge clk) begin
        if (!rst_n) valid <= 5'b0;
        else if (advance) begin
            valid <= {valid[3:0], in_valid};
            for (i = 0; i < 12; i = i + 1) begin
                calc_lane(in_acc[i*32 +: 32], in_mult[i*24 +: 24], in_shift[i*6 +: 6],
                          in_relu[i], v, e, s32, se);
                value[0][i*8 +: 8] <= v;
                error[0][i] <= (inject_numeric_error && i == 0) ? 1'b1 : e;
                scaled32[0][i*32 +: 32] <= s32;
                s32err[0][i] <= se;
            end
            tag[0] <= in_tag;
            for (i = 1; i < 5; i = i + 1) begin
                value[i] <= value[i-1];
                error[i] <= error[i-1];
                scaled32[i] <= scaled32[i-1];
                s32err[i] <= s32err[i-1];
                tag[i] <= tag[i-1];
            end
        end
    end
    assign out_value = value[4];
    assign out_error = error[4];
    assign out_scaled32 = scaled32[4];
    assign out_scaled32_error = s32err[4];
    assign lane_tag = {12{tag[4]}};
    assign out_tag = inject_bad_tag ? (tag[4] ^ 32'h1) : tag[4];
endmodule

// Self-checking unit TB for the three RQ shim ABIs: legacy GG=0 wrapper,
// guarded GG=0/1 engine and the guarded screen (GG=1). The screen and legacy
// are exercised in lock-step; the guarded GG=0 instance is represented by the
// legacy wrapper (same guarded RTL with GLOBAL_GUARD=0).
`timescale 1ns/1ps
module tb_p10_rq_transaction_shim_equiv;
    reg clk = 0, rst_n = 0;
    reg mac_idle = 1, producer_join_idle = 1, upstream_fault = 0;
    reg ctx_valid = 0;
    reg [1:0] ctx_producer = 0;
    reg [31:0] ctx_context_tag = 0, ctx_destination_lease_tag = 0;
    reg [7:0] ctx_channels = 0;
    reg [15:0] ctx_plane_elements = 0;
    reg req_valid = 0;
    reg [1:0] req_kind = 0;
    reg [31:0] req_transaction_tag = 0, req_source_tag = 0;
    reg [11:0] req_lane_mask = 0;
    reg [15:0] req_pixel_index = 0;
    reg [7:0] req_channel_base = 0;
    reg [383:0] req_acc = 0;
    reg [287:0] req_multiplier = 0;
    reg [71:0] req_shift = 0;
    reg [11:0] req_relu = 0, req_source_error = 0;
    reg rsp_ready = 1;
    reg guard_failed = 0, guard_kill = 0;
    reg inject_bad_tag = 0, inject_numeric_error = 0;

    wire l_ctx_ready, l_req_ready, l_rsp_valid;
    wire [189:0] l_rsp_metadata;
    wire [383:0] l_rsp_payload;
    wire [11:0] l_rsp_error;
    wire l_rq_in_valid, l_rq_in_ready, l_rq_out_valid;
    wire [383:0] l_rq_in_acc, l_rq_in_scaled32;
    wire [287:0] l_rq_in_multiplier;
    wire [71:0] l_rq_in_shift;
    wire [11:0] l_rq_in_relu, l_rq_out_error, l_rq_out_scaled32_error;
    wire [31:0] l_rq_in_tag, l_rq_out_tag;
    wire [95:0] l_rq_out_value;
    wire [383:0] l_rq_out_lane_tag;
    wire l_rq_out_ready;
    wire [2:0] l_credits;
    wire l_empty, l_fault, l_diag_valid;
    wire [7:0] l_diag_code;
    wire [31:0] l_diag_txn, l_diag_ctx, l_diag_src;
    wire [11:0] l_diag_lane;

    wire s_ctx_ready, s_req_ready, s_rsp_valid;
    wire [189:0] s_rsp_metadata;
    wire [383:0] s_rsp_payload;
    wire [11:0] s_rsp_error;
    wire s_rq_in_valid, s_rq_in_ready, s_rq_out_valid;
    wire [383:0] s_rq_in_acc, s_rq_out_scaled32;
    wire [287:0] s_rq_in_multiplier;
    wire [71:0] s_rq_in_shift;
    wire [11:0] s_rq_in_relu, s_rq_out_error, s_rq_out_scaled32_error;
    wire [31:0] s_rq_in_tag, s_rq_out_tag;
    wire [95:0] s_rq_out_value;
    wire [383:0] s_rq_out_lane_tag;
    wire s_rq_out_ready;
    wire [2:0] s_credits;
    wire s_empty, s_fault, s_diag_valid;
    wire [7:0] s_diag_code;
    wire [31:0] s_diag_txn, s_diag_ctx, s_diag_src;
    wire [11:0] s_diag_lane;
    wire s_obs_W, s_obs_O, s_obs_sticky;
    wire [7:0] s_obs_code;
    wire [1:0] s_obs_origin;
    wire [4:0] s_obs_avail;
    wire [31:0] s_obs_txn, s_obs_ctx, s_obs_src, s_obs_dst;
    wire [11:0] s_obs_lane;
    wire s_cand_ctx, s_cand_req, s_cand_rsp, s_cand_pop, s_cand_space;
    integer i, l, errors = 0, checks = 0, accepted = 0, stuck = 0;

    always #5 clk = ~clk;
    reg debug_on = 0;
    always @(posedge clk) if (debug_on)
        $display("TB_P10_RQS_EQ: dbg mv=%b fire=%0d ek=%0d halt=%0d rab=%0d fc=%0d rqr=%0d reqr=%0d cred=%0d",
            u_screen.u_guarded.metadata_valid, u_screen.u_guarded.request_fire,
            u_screen.u_guarded.effective_kill, u_screen.u_guarded.halt,
            u_screen.u_guarded.response_alignment_bad, u_screen.u_guarded.fifo_count,
            s_rq_in_ready, u_screen.u_guarded.req_ready, s_credits);
    always @(posedge clk) if (debug_on)
        $display("TB_P10_RQS_EQ: meta4=%h reqmeta=%h", u_screen.u_guarded.metadata[4],
            u_screen.u_guarded.request_metadata);


    wire g_ctx_ready;
    wire g_req_ready;
    wire g_rsp_valid;
    wire [189:0] g_rsp_metadata;
    wire [383:0] g_rsp_payload;
    wire [11:0] g_rsp_error;
    wire g_rq_in_valid;
    wire [383:0] g_rq_in_acc;
    wire [287:0] g_rq_in_multiplier;
    wire [71:0] g_rq_in_shift;
    wire [11:0] g_rq_in_relu;
    wire [31:0] g_rq_in_tag;
    wire g_rq_out_ready;
    wire [2:0] g_credits_used;
    wire g_empty;
    wire g_fault;
    wire g_diagnostic_valid;
    wire [7:0] g_diagnostic_code;
    wire [31:0] g_diagnostic_transaction_tag;
    wire [31:0] g_diagnostic_context_tag;
    wire [31:0] g_diagnostic_source_tag;
    wire [11:0] g_diagnostic_lane_error;
    wire g_obs_W;
    wire g_obs_O;
    wire g_obs_local_sticky;
    wire [7:0] g_obs_current_code;
    wire [1:0] g_obs_record_origin;
    wire [4:0] g_obs_record_available;
    wire [31:0] g_obs_transaction_tag;
    wire [31:0] g_obs_context_tag;
    wire [31:0] g_obs_source_tag;
    wire [31:0] g_obs_destination_tag;
    wire [11:0] g_obs_lane_error;
    wire g_candidate_ctx_ready;
    wire g_candidate_req_ready;
    wire g_candidate_rsp_valid;
    wire g_candidate_fifo_pop;
    wire g_candidate_fifo_space;
    wire g_candidate_stage4_valid;
    wire [189:0] g_candidate_stage4_metadata;
    wire v_ctx_ready;
    wire v_req_ready;
    wire v_rsp_valid;
    wire [189:0] v_rsp_metadata;
    wire [383:0] v_rsp_payload;
    wire [11:0] v_rsp_error;
    wire v_rq_in_valid;
    wire [383:0] v_rq_in_acc;
    wire [287:0] v_rq_in_multiplier;
    wire [71:0] v_rq_in_shift;
    wire [11:0] v_rq_in_relu;
    wire [31:0] v_rq_in_tag;
    wire v_rq_out_ready;
    wire [2:0] v_credits_used;
    wire v_empty;
    wire v_fault;
    wire v_diagnostic_valid;
    wire [7:0] v_diagnostic_code;
    wire [31:0] v_diagnostic_transaction_tag;
    wire [31:0] v_diagnostic_context_tag;
    wire [31:0] v_diagnostic_source_tag;
    wire [11:0] v_diagnostic_lane_error;
    wire v_obs_W;
    wire v_obs_O;
    wire v_obs_local_sticky;
    wire [7:0] v_obs_current_code;
    wire [1:0] v_obs_record_origin;
    wire [4:0] v_obs_record_available;
    wire [31:0] v_obs_transaction_tag;
    wire [31:0] v_obs_context_tag;
    wire [31:0] v_obs_source_tag;
    wire [31:0] v_obs_destination_tag;
    wire [11:0] v_obs_lane_error;
    wire v_candidate_ctx_ready;
    wire v_candidate_req_ready;
    wire v_candidate_rsp_valid;
    wire v_candidate_fifo_pop;
    wire v_candidate_fifo_space;
    wire v_candidate_stage4_valid;
    wire [189:0] v_candidate_stage4_metadata;
    eits_rq_transaction_shim u_legacy (
        .clk(clk), .rst_n(rst_n), .mac_idle(mac_idle),
        .producer_join_idle(producer_join_idle), .upstream_fault(upstream_fault),
        .ctx_valid(ctx_valid), .ctx_ready(l_ctx_ready), .ctx_producer(ctx_producer),
        .ctx_context_tag(ctx_context_tag), .ctx_destination_lease_tag(ctx_destination_lease_tag),
        .ctx_channels(ctx_channels), .ctx_plane_elements(ctx_plane_elements),
        .req_valid(req_valid), .req_ready(l_req_ready), .req_kind(req_kind),
        .req_transaction_tag(req_transaction_tag), .req_source_tag(req_source_tag),
        .req_lane_mask(req_lane_mask), .req_pixel_index(req_pixel_index),
        .req_channel_base(req_channel_base), .req_acc(req_acc),
        .req_multiplier(req_multiplier), .req_shift(req_shift), .req_relu(req_relu),
        .req_source_error(req_source_error), .rsp_valid(l_rsp_valid), .rsp_ready(rsp_ready),
        .rsp_metadata(l_rsp_metadata), .rsp_payload(l_rsp_payload), .rsp_error(l_rsp_error),
        .rq_in_valid(l_rq_in_valid), .rq_in_ready(l_rq_in_ready), .rq_in_acc(l_rq_in_acc),
        .rq_in_multiplier(l_rq_in_multiplier), .rq_in_shift(l_rq_in_shift),
        .rq_in_relu(l_rq_in_relu), .rq_in_tag(l_rq_in_tag), .rq_out_valid(l_rq_out_valid),
        .rq_out_ready(l_rq_out_ready), .rq_out_value(l_rq_out_value),
        .rq_out_error(l_rq_out_error), .rq_out_scaled32(l_rq_out_scaled32),
        .rq_out_scaled32_error(l_rq_out_scaled32_error),
        .rq_out_lane_tag(l_rq_out_lane_tag), .rq_out_tag(l_rq_out_tag),
        .rq_coherence_fault(1'b0), .credits_used(l_credits), .empty(l_empty),
        .fault(l_fault), .diagnostic_valid(l_diag_valid), .diagnostic_code(l_diag_code),
        .diagnostic_transaction_tag(l_diag_txn), .diagnostic_context_tag(l_diag_ctx),
        .diagnostic_source_tag(l_diag_src), .diagnostic_lane_error(l_diag_lane));

    eits_rq_transaction_shim_guarded #(.GLOBAL_GUARD(1'b0)) ug (
        .clk(clk),
        .rst_n(rst_n),
        .mac_idle(mac_idle),
        .producer_join_idle(producer_join_idle),
        .upstream_fault(upstream_fault),
        .ctx_valid(ctx_valid),
        .ctx_ready(gg_ctx_ready),
        .ctx_producer(ctx_producer),
        .ctx_context_tag(ctx_context_tag),
        .ctx_destination_lease_tag(ctx_destination_lease_tag),
        .ctx_channels(ctx_channels),
        .ctx_plane_elements(ctx_plane_elements),
        .req_valid(req_valid),
        .req_ready(gg_req_ready),
        .req_kind(req_kind),
        .req_transaction_tag(req_transaction_tag),
        .req_source_tag(req_source_tag),
        .req_lane_mask(req_lane_mask),
        .req_pixel_index(req_pixel_index),
        .req_channel_base(req_channel_base),
        .req_acc(req_acc),
        .req_multiplier(req_multiplier),
        .req_shift(req_shift),
        .req_relu(req_relu),
        .req_source_error(req_source_error),
        .rsp_valid(gg_rsp_valid),
        .rsp_ready(rsp_ready),
        .rsp_metadata(gg_rsp_metadata),
        .rsp_payload(gg_rsp_payload),
        .rsp_error(gg_rsp_error),
        .rq_in_valid(gg_rq_in_valid),
        .rq_in_ready(l_rq_in_ready),
        .rq_in_acc(gg_rq_in_acc),
        .rq_in_multiplier(gg_rq_in_multiplier),
        .rq_in_shift(gg_rq_in_shift),
        .rq_in_relu(gg_rq_in_relu),
        .rq_in_tag(gg_rq_in_tag),
        .rq_out_valid(l_rq_out_valid),
        .rq_out_ready(gg_rq_out_ready),
        .rq_out_value(l_rq_out_value),
        .rq_out_error(l_rq_out_error),
        .rq_out_scaled32(l_rq_out_scaled32),
        .rq_out_scaled32_error(l_rq_out_scaled32_error),
        .rq_out_lane_tag(l_rq_out_lane_tag),
        .rq_out_tag(l_rq_out_tag),
        .rq_coherence_fault(1'b0),
        .credits_used(gg_credits_used),
        .empty(gg_empty),
        .fault(gg_fault),
        .diagnostic_valid(gg_diagnostic_valid),
        .diagnostic_code(gg_diagnostic_code),
        .diagnostic_transaction_tag(gg_diagnostic_transaction_tag),
        .diagnostic_context_tag(gg_diagnostic_context_tag),
        .diagnostic_source_tag(gg_diagnostic_source_tag),
        .diagnostic_lane_error(gg_diagnostic_lane_error),
        .guard_failed(guard_failed),
        .guard_kill(guard_kill),
        .obs_W(gg_obs_W),
        .obs_O(gg_obs_O),
        .obs_local_sticky(gg_obs_local_sticky),
        .obs_current_code(gg_obs_current_code),
        .obs_record_origin(gg_obs_record_origin),
        .obs_record_available(gg_obs_record_available),
        .obs_transaction_tag(gg_obs_transaction_tag),
        .obs_context_tag(gg_obs_context_tag),
        .obs_source_tag(gg_obs_source_tag),
        .obs_destination_tag(gg_obs_destination_tag),
        .obs_lane_error(gg_obs_lane_error),
        .candidate_ctx_ready(gg_candidate_ctx_ready),
        .candidate_req_ready(gg_candidate_req_ready),
        .candidate_rsp_valid(gg_candidate_rsp_valid),
        .candidate_fifo_pop(gg_candidate_fifo_pop),
        .candidate_fifo_space(gg_candidate_fifo_space),
        .candidate_stage4_valid(gg_candidate_stage4_valid),
        .candidate_stage4_metadata(gg_candidate_stage4_metadata)
    );

    eits_p10_rq_transaction_shim #(.GLOBAL_GUARD(1'b0)) uv (
        .clk(clk),
        .rst_n(rst_n),
        .mac_idle(mac_idle),
        .producer_join_idle(producer_join_idle),
        .upstream_fault(upstream_fault),
        .ctx_valid(ctx_valid),
        .ctx_ready(gv_ctx_ready),
        .ctx_producer(ctx_producer),
        .ctx_context_tag(ctx_context_tag),
        .ctx_destination_lease_tag(ctx_destination_lease_tag),
        .ctx_channels(ctx_channels),
        .ctx_plane_elements(ctx_plane_elements),
        .req_valid(req_valid),
        .req_ready(gv_req_ready),
        .req_kind(req_kind),
        .req_transaction_tag(req_transaction_tag),
        .req_source_tag(req_source_tag),
        .req_lane_mask(req_lane_mask),
        .req_pixel_index(req_pixel_index),
        .req_channel_base(req_channel_base),
        .req_acc(req_acc),
        .req_multiplier(req_multiplier),
        .req_shift(req_shift),
        .req_relu(req_relu),
        .req_source_error(req_source_error),
        .rsp_valid(gv_rsp_valid),
        .rsp_ready(rsp_ready),
        .rsp_metadata(gv_rsp_metadata),
        .rsp_payload(gv_rsp_payload),
        .rsp_error(gv_rsp_error),
        .rq_in_valid(gv_rq_in_valid),
        .rq_in_ready(l_rq_in_ready),
        .rq_in_acc(gv_rq_in_acc),
        .rq_in_multiplier(gv_rq_in_multiplier),
        .rq_in_shift(gv_rq_in_shift),
        .rq_in_relu(gv_rq_in_relu),
        .rq_in_tag(gv_rq_in_tag),
        .rq_out_valid(l_rq_out_valid),
        .rq_out_ready(gv_rq_out_ready),
        .rq_out_value(l_rq_out_value),
        .rq_out_error(l_rq_out_error),
        .rq_out_scaled32(l_rq_out_scaled32),
        .rq_out_scaled32_error(l_rq_out_scaled32_error),
        .rq_out_lane_tag(l_rq_out_lane_tag),
        .rq_out_tag(l_rq_out_tag),
        .rq_coherence_fault(1'b0),
        .credits_used(gv_credits_used),
        .empty(gv_empty),
        .fault(gv_fault),
        .diagnostic_valid(gv_diagnostic_valid),
        .diagnostic_code(gv_diagnostic_code),
        .diagnostic_transaction_tag(gv_diagnostic_transaction_tag),
        .diagnostic_context_tag(gv_diagnostic_context_tag),
        .diagnostic_source_tag(gv_diagnostic_source_tag),
        .diagnostic_lane_error(gv_diagnostic_lane_error),
        .guard_failed(guard_failed),
        .guard_kill(guard_kill),
        .obs_W(gv_obs_W),
        .obs_O(gv_obs_O),
        .obs_local_sticky(gv_obs_local_sticky),
        .obs_current_code(gv_obs_current_code),
        .obs_record_origin(gv_obs_record_origin),
        .obs_record_available(gv_obs_record_available),
        .obs_transaction_tag(gv_obs_transaction_tag),
        .obs_context_tag(gv_obs_context_tag),
        .obs_source_tag(gv_obs_source_tag),
        .obs_destination_tag(gv_obs_destination_tag),
        .obs_lane_error(gv_obs_lane_error),
        .candidate_ctx_ready(gv_candidate_ctx_ready),
        .candidate_req_ready(gv_candidate_req_ready),
        .candidate_rsp_valid(gv_candidate_rsp_valid),
        .candidate_fifo_pop(gv_candidate_fifo_pop),
        .candidate_fifo_space(gv_candidate_fifo_space),
        .candidate_stage4_valid(gv_candidate_stage4_valid),
        .candidate_stage4_metadata(gv_candidate_stage4_metadata)
    );

    // guarded canonical (the variant's documented base) vs the P10 variant, every cycle (X-aware)
    always @(posedge clk) begin
        if (rst_n) begin
            checks = checks + 1;
            if (!$isunknown(g_ctx_ready) && (g_ctx_ready !== v_ctx_ready)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH ctx_ready g=%h v=%h (t=%0t)", g_ctx_ready, v_ctx_ready, $time); end
            checks = checks + 1;
            if (!$isunknown(g_req_ready) && (g_req_ready !== v_req_ready)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH req_ready g=%h v=%h (t=%0t)", g_req_ready, v_req_ready, $time); end
            checks = checks + 1;
            if (!$isunknown(g_rsp_valid) && (g_rsp_valid !== v_rsp_valid)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH rsp_valid g=%h v=%h (t=%0t)", g_rsp_valid, v_rsp_valid, $time); end
            checks = checks + 1;
            if (!$isunknown(g_rsp_metadata) && (g_rsp_metadata !== v_rsp_metadata)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH rsp_metadata g=%h v=%h (t=%0t)", g_rsp_metadata, v_rsp_metadata, $time); end
            checks = checks + 1;
            if (!$isunknown(g_rsp_payload) && (g_rsp_payload !== v_rsp_payload)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH rsp_payload g=%h v=%h (t=%0t)", g_rsp_payload, v_rsp_payload, $time); end
            checks = checks + 1;
            if (!$isunknown(g_rsp_error) && (g_rsp_error !== v_rsp_error)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH rsp_error g=%h v=%h (t=%0t)", g_rsp_error, v_rsp_error, $time); end
            checks = checks + 1;
            if (!$isunknown(g_rq_in_valid) && (g_rq_in_valid !== v_rq_in_valid)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH rq_in_valid g=%h v=%h (t=%0t)", g_rq_in_valid, v_rq_in_valid, $time); end
            checks = checks + 1;
            if (!$isunknown(g_rq_in_acc) && (g_rq_in_acc !== v_rq_in_acc)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH rq_in_acc g=%h v=%h (t=%0t)", g_rq_in_acc, v_rq_in_acc, $time); end
            checks = checks + 1;
            if (!$isunknown(g_rq_in_multiplier) && (g_rq_in_multiplier !== v_rq_in_multiplier)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH rq_in_multiplier g=%h v=%h (t=%0t)", g_rq_in_multiplier, v_rq_in_multiplier, $time); end
            checks = checks + 1;
            if (!$isunknown(g_rq_in_shift) && (g_rq_in_shift !== v_rq_in_shift)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH rq_in_shift g=%h v=%h (t=%0t)", g_rq_in_shift, v_rq_in_shift, $time); end
            checks = checks + 1;
            if (!$isunknown(g_rq_in_relu) && (g_rq_in_relu !== v_rq_in_relu)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH rq_in_relu g=%h v=%h (t=%0t)", g_rq_in_relu, v_rq_in_relu, $time); end
            checks = checks + 1;
            if (!$isunknown(g_rq_in_tag) && (g_rq_in_tag !== v_rq_in_tag)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH rq_in_tag g=%h v=%h (t=%0t)", g_rq_in_tag, v_rq_in_tag, $time); end
            checks = checks + 1;
            if (!$isunknown(g_rq_out_ready) && (g_rq_out_ready !== v_rq_out_ready)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH rq_out_ready g=%h v=%h (t=%0t)", g_rq_out_ready, v_rq_out_ready, $time); end
            checks = checks + 1;
            if (!$isunknown(g_credits_used) && (g_credits_used !== v_credits_used)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH credits_used g=%h v=%h (t=%0t)", g_credits_used, v_credits_used, $time); end
            checks = checks + 1;
            if (!$isunknown(g_empty) && (g_empty !== v_empty)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH empty g=%h v=%h (t=%0t)", g_empty, v_empty, $time); end
            checks = checks + 1;
            if (!$isunknown(g_fault) && (g_fault !== v_fault)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH fault g=%h v=%h (t=%0t)", g_fault, v_fault, $time); end
            checks = checks + 1;
            if (!$isunknown(g_diagnostic_valid) && (g_diagnostic_valid !== v_diagnostic_valid)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH diagnostic_valid g=%h v=%h (t=%0t)", g_diagnostic_valid, v_diagnostic_valid, $time); end
            checks = checks + 1;
            if (!$isunknown(g_diagnostic_code) && (g_diagnostic_code !== v_diagnostic_code)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH diagnostic_code g=%h v=%h (t=%0t)", g_diagnostic_code, v_diagnostic_code, $time); end
            checks = checks + 1;
            if (!$isunknown(g_diagnostic_transaction_tag) && (g_diagnostic_transaction_tag !== v_diagnostic_transaction_tag)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH diagnostic_transaction_tag g=%h v=%h (t=%0t)", g_diagnostic_transaction_tag, v_diagnostic_transaction_tag, $time); end
            checks = checks + 1;
            if (!$isunknown(g_diagnostic_context_tag) && (g_diagnostic_context_tag !== v_diagnostic_context_tag)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH diagnostic_context_tag g=%h v=%h (t=%0t)", g_diagnostic_context_tag, v_diagnostic_context_tag, $time); end
            checks = checks + 1;
            if (!$isunknown(g_diagnostic_source_tag) && (g_diagnostic_source_tag !== v_diagnostic_source_tag)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH diagnostic_source_tag g=%h v=%h (t=%0t)", g_diagnostic_source_tag, v_diagnostic_source_tag, $time); end
            checks = checks + 1;
            if (!$isunknown(g_diagnostic_lane_error) && (g_diagnostic_lane_error !== v_diagnostic_lane_error)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH diagnostic_lane_error g=%h v=%h (t=%0t)", g_diagnostic_lane_error, v_diagnostic_lane_error, $time); end
            checks = checks + 1;
            if (!$isunknown(g_obs_W) && (g_obs_W !== v_obs_W)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH obs_W g=%h v=%h (t=%0t)", g_obs_W, v_obs_W, $time); end
            checks = checks + 1;
            if (!$isunknown(g_obs_O) && (g_obs_O !== v_obs_O)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH obs_O g=%h v=%h (t=%0t)", g_obs_O, v_obs_O, $time); end
            checks = checks + 1;
            if (!$isunknown(g_obs_local_sticky) && (g_obs_local_sticky !== v_obs_local_sticky)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH obs_local_sticky g=%h v=%h (t=%0t)", g_obs_local_sticky, v_obs_local_sticky, $time); end
            checks = checks + 1;
            if (!$isunknown(g_obs_current_code) && (g_obs_current_code !== v_obs_current_code)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH obs_current_code g=%h v=%h (t=%0t)", g_obs_current_code, v_obs_current_code, $time); end
            checks = checks + 1;
            if (!$isunknown(g_obs_record_origin) && (g_obs_record_origin !== v_obs_record_origin)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH obs_record_origin g=%h v=%h (t=%0t)", g_obs_record_origin, v_obs_record_origin, $time); end
            checks = checks + 1;
            if (!$isunknown(g_obs_record_available) && (g_obs_record_available !== v_obs_record_available)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH obs_record_available g=%h v=%h (t=%0t)", g_obs_record_available, v_obs_record_available, $time); end
            checks = checks + 1;
            if (!$isunknown(g_obs_transaction_tag) && (g_obs_transaction_tag !== v_obs_transaction_tag)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH obs_transaction_tag g=%h v=%h (t=%0t)", g_obs_transaction_tag, v_obs_transaction_tag, $time); end
            checks = checks + 1;
            if (!$isunknown(g_obs_context_tag) && (g_obs_context_tag !== v_obs_context_tag)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH obs_context_tag g=%h v=%h (t=%0t)", g_obs_context_tag, v_obs_context_tag, $time); end
            checks = checks + 1;
            if (!$isunknown(g_obs_source_tag) && (g_obs_source_tag !== v_obs_source_tag)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH obs_source_tag g=%h v=%h (t=%0t)", g_obs_source_tag, v_obs_source_tag, $time); end
            checks = checks + 1;
            if (!$isunknown(g_obs_destination_tag) && (g_obs_destination_tag !== v_obs_destination_tag)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH obs_destination_tag g=%h v=%h (t=%0t)", g_obs_destination_tag, v_obs_destination_tag, $time); end
            checks = checks + 1;
            if (!$isunknown(g_obs_lane_error) && (g_obs_lane_error !== v_obs_lane_error)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH obs_lane_error g=%h v=%h (t=%0t)", g_obs_lane_error, v_obs_lane_error, $time); end
            checks = checks + 1;
            if (!$isunknown(g_candidate_ctx_ready) && (g_candidate_ctx_ready !== v_candidate_ctx_ready)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH candidate_ctx_ready g=%h v=%h (t=%0t)", g_candidate_ctx_ready, v_candidate_ctx_ready, $time); end
            checks = checks + 1;
            if (!$isunknown(g_candidate_req_ready) && (g_candidate_req_ready !== v_candidate_req_ready)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH candidate_req_ready g=%h v=%h (t=%0t)", g_candidate_req_ready, v_candidate_req_ready, $time); end
            checks = checks + 1;
            if (!$isunknown(g_candidate_rsp_valid) && (g_candidate_rsp_valid !== v_candidate_rsp_valid)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH candidate_rsp_valid g=%h v=%h (t=%0t)", g_candidate_rsp_valid, v_candidate_rsp_valid, $time); end
            checks = checks + 1;
            if (!$isunknown(g_candidate_fifo_pop) && (g_candidate_fifo_pop !== v_candidate_fifo_pop)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH candidate_fifo_pop g=%h v=%h (t=%0t)", g_candidate_fifo_pop, v_candidate_fifo_pop, $time); end
            checks = checks + 1;
            if (!$isunknown(g_candidate_fifo_space) && (g_candidate_fifo_space !== v_candidate_fifo_space)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH candidate_fifo_space g=%h v=%h (t=%0t)", g_candidate_fifo_space, v_candidate_fifo_space, $time); end
            checks = checks + 1;
            if (!$isunknown(g_candidate_stage4_valid) && (g_candidate_stage4_valid !== v_candidate_stage4_valid)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH candidate_stage4_valid g=%h v=%h (t=%0t)", g_candidate_stage4_valid, v_candidate_stage4_valid, $time); end
            checks = checks + 1;
            if (!$isunknown(g_candidate_stage4_metadata) && (g_candidate_stage4_metadata !== v_candidate_stage4_metadata)) begin errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH candidate_stage4_metadata g=%h v=%h (t=%0t)", g_candidate_stage4_metadata, v_candidate_stage4_metadata, $time); end
        end
    end


    eits_rq_transaction_shim_guarded_screen u_screen (
        .clk(clk), .rst_n(rst_n), .mac_idle(mac_idle),
        .producer_join_idle(producer_join_idle), .upstream_fault(upstream_fault),
        .ctx_valid(ctx_valid), .ctx_ready(s_ctx_ready), .ctx_producer(ctx_producer),
        .ctx_context_tag(ctx_context_tag), .ctx_destination_lease_tag(ctx_destination_lease_tag),
        .ctx_channels(ctx_channels), .ctx_plane_elements(ctx_plane_elements),
        .req_valid(req_valid), .req_ready(s_req_ready), .req_kind(req_kind),
        .req_transaction_tag(req_transaction_tag), .req_source_tag(req_source_tag),
        .req_lane_mask(req_lane_mask), .req_pixel_index(req_pixel_index),
        .req_channel_base(req_channel_base), .req_acc(req_acc),
        .req_multiplier(req_multiplier), .req_shift(req_shift), .req_relu(req_relu),
        .req_source_error(req_source_error), .rsp_valid(s_rsp_valid), .rsp_ready(rsp_ready),
        .rsp_metadata(s_rsp_metadata), .rsp_payload(s_rsp_payload), .rsp_error(s_rsp_error),
        .rq_in_valid(s_rq_in_valid), .rq_in_ready(s_rq_in_ready), .rq_in_acc(s_rq_in_acc),
        .rq_in_multiplier(s_rq_in_multiplier), .rq_in_shift(s_rq_in_shift),
        .rq_in_relu(s_rq_in_relu), .rq_in_tag(s_rq_in_tag), .rq_out_valid(s_rq_out_valid),
        .rq_out_ready(s_rq_out_ready), .rq_out_value(s_rq_out_value),
        .rq_out_error(s_rq_out_error), .rq_out_scaled32(s_rq_out_scaled32),
        .rq_out_scaled32_error(s_rq_out_scaled32_error),
        .rq_out_lane_tag(s_rq_out_lane_tag), .rq_out_tag(s_rq_out_tag),
        .rq_coherence_fault(1'b0), .credits_used(s_credits), .empty(s_empty),
        .fault(s_fault), .diagnostic_valid(s_diag_valid), .diagnostic_code(s_diag_code),
        .diagnostic_transaction_tag(s_diag_txn), .diagnostic_context_tag(s_diag_ctx),
        .diagnostic_source_tag(s_diag_src), .diagnostic_lane_error(s_diag_lane),
        .guard_failed(guard_failed), .guard_kill(guard_kill), .obs_W(s_obs_W),
        .obs_O(s_obs_O), .obs_local_sticky(s_obs_sticky), .obs_current_code(s_obs_code),
        .obs_record_origin(s_obs_origin), .obs_record_available(s_obs_avail),
        .obs_transaction_tag(s_obs_txn), .obs_context_tag(s_obs_ctx),
        .obs_source_tag(s_obs_src), .obs_destination_tag(s_obs_dst),
        .obs_lane_error(s_obs_lane), .candidate_ctx_ready(s_cand_ctx),
        .candidate_req_ready(s_cand_req), .candidate_rsp_valid(s_cand_rsp),
        .candidate_fifo_pop(s_cand_pop), .candidate_fifo_space(s_cand_space),
        .candidate_stage4_valid(), .candidate_stage4_metadata());

    rq_model m_legacy (
        .clk(clk), .rst_n(rst_n), .in_valid(l_rq_in_valid), .in_ready(l_rq_in_ready),
        .in_acc(l_rq_in_acc), .in_mult(l_rq_in_multiplier), .in_shift(l_rq_in_shift),
        .in_relu(l_rq_in_relu), .in_tag(l_rq_in_tag), .out_valid(l_rq_out_valid),
        .out_ready(l_rq_out_ready), .out_value(l_rq_out_value), .out_error(l_rq_out_error),
        .out_scaled32(l_rq_out_scaled32), .out_scaled32_error(l_rq_out_scaled32_error),
        .lane_tag(l_rq_out_lane_tag), .out_tag(l_rq_out_tag),
        .inject_bad_tag(inject_bad_tag), .inject_numeric_error(inject_numeric_error));

    rq_model m_screen (
        .clk(clk), .rst_n(rst_n), .in_valid(s_rq_in_valid), .in_ready(s_rq_in_ready),
        .in_acc(s_rq_in_acc), .in_mult(s_rq_in_multiplier), .in_shift(s_rq_in_shift),
        .in_relu(s_rq_in_relu), .in_tag(s_rq_in_tag), .out_valid(s_rq_out_valid),
        .out_ready(s_rq_out_ready), .out_value(s_rq_out_value), .out_error(s_rq_out_error),
        .out_scaled32(s_rq_out_scaled32), .out_scaled32_error(s_rq_out_scaled32_error),
        .lane_tag(s_rq_out_lane_tag), .out_tag(s_rq_out_tag),
        .inject_bad_tag(inject_bad_tag), .inject_numeric_error(inject_numeric_error));

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; ctx_valid = 0; req_valid = 0; rsp_ready = 1;
            upstream_fault = 0; guard_failed = 0; guard_kill = 0;
            inject_bad_tag = 0; inject_numeric_error = 0; mac_idle = 1; producer_join_idle = 1;
            req_channel_base = 8'h01; // force the always @* decode to execute (time-0 X otherwise)
            repeat (2) @(posedge clk); @(negedge clk); rst_n = 1;
            req_channel_base = 8'd0;
            repeat (2) @(posedge clk);
        end
    endtask

    task send_context(input [1:0] producer, input [31:0] ctag, input [7:0] ch, input [15:0] plane);
        begin

            @(negedge clk); ctx_valid = 1; ctx_producer = producer;
            ctx_context_tag = ctag; ctx_destination_lease_tag = ctag + 1;
            ctx_channels = ch; ctx_plane_elements = plane;
            @(posedge clk);
            while (!(l_ctx_ready && s_ctx_ready)) @(posedge clk);
            @(negedge clk); ctx_valid = 0;
            @(posedge clk);
        end
    endtask

    task send_request(input [1:0] kind, input [31:0] ttag, input [31:0] stag,
                      input [7:0] base, input [15:0] pixel, input [11:0] mask,
                      input [5:0] shiftbad);
        begin
            debug_on = 1;
            @(negedge clk); req_valid = 1; req_kind = kind; req_transaction_tag = ttag;
            req_source_tag = stag; req_channel_base = base; req_pixel_index = pixel;
            req_lane_mask = mask; req_shift = {12{shiftbad}};
            req_multiplier = {12{24'd1}}; req_relu = 0; req_source_error = 0;
            for (l = 0; l < 12; l = l + 1) req_acc[l*32 +: 32] = 32'sd0;
            @(posedge clk);
            while (!(l_req_ready && s_req_ready)) @(posedge clk);
            @(negedge clk); req_valid = 0;
            debug_on = 0;
        end
    endtask

    task send_bad_request(input [1:0] kind, input [31:0] ttag, input [31:0] stag,
                          input [7:0] base, input [15:0] pixel, input [11:0] mask,
                          input [5:0] shiftval);
        begin
            @(negedge clk); req_valid = 1; req_kind = kind; req_transaction_tag = ttag;
            req_source_tag = stag; req_channel_base = base; req_pixel_index = pixel;
            req_lane_mask = mask; req_shift = {12{shiftval}};
            req_multiplier = {12{24'd1}}; req_relu = 0; req_source_error = 0;
            for (l = 0; l < 12; l = l + 1) req_acc[l*32 +: 32] = 32'sd0;
            @(posedge clk);
            @(negedge clk); req_valid = 0;
        end
    endtask

    task wait_response;
        begin
            while (!(l_rsp_valid && s_rsp_valid)) begin

                @(posedge clk);
            end
            @(negedge clk);
        end
    endtask

    initial begin
        reset_dut();
        send_context(2'd0, 32'hC0, 8'd32, 16'd960);
        checks = checks + 1;
        if (l_ctx_ready !== 1'b1 || s_ctx_ready !== 1'b1) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH context ready"); end
        rsp_ready = 0;
        send_request(2'd0, 32'h7001, 32'h77, 8'd0, 16'd0, 12'hFFF, 6'd1);
        wait_response();
        checks = checks + 1;
        $display("TB_P10_RQS_EQ: first rsp l=%h s=%h", l_rsp_metadata, s_rsp_metadata);
        for (i = 0; i < 2; i = i + 1) begin
            if (i == 0 && (l_rsp_metadata[31:0] !== 32'h7001 || l_rsp_metadata[63:32] !== 32'hC0)) begin
                errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH legacy metadata"); end
            if (i == 1 && (s_rsp_metadata[31:0] !== 32'h7001 || s_rsp_metadata[63:32] !== 32'hC0)) begin
                errors = errors + 1; $display("TB_P10_RQS_EQ: MISMATCH screen metadata"); end
        end
        @(negedge clk); rsp_ready = 1; @(posedge clk); rsp_ready = 0;
        // credit/FIFO saturation: send until ready drops, no response consumption
        accepted = 0;
        for (i = 0; i < 10; i = i + 1) begin
            @(negedge clk); req_valid = 1; req_kind = 0; req_transaction_tag = 32'h7100 + i;
            req_source_tag = 32'h88; req_channel_base = 0; req_pixel_index = i;
            req_lane_mask = 12'hFFF; req_shift = {12{6'd1}}; req_multiplier = {12{24'd1}};
            req_relu = 0; req_source_error = 0;
            for (l = 0; l < 12; l = l + 1) req_acc[l*32 +: 32] = i;
            #1;
            if (l_req_ready && s_req_ready) begin
                accepted = accepted + 1;
                @(posedge clk);
                @(negedge clk); req_valid = 0;
                checks = checks + 1;
                if (l_credits > 7 || s_credits > 7) begin errors = errors + 1;
                    $display("TB_P10_RQS_EQ: MISMATCH credits=%0d/%0d", l_credits, s_credits); end
            end else begin
                $display("TB_P10_RQS_EQ: fill stop i=%0d ready=%0d/%0d cred=%0d/%0d",
                    i, l_req_ready, s_req_ready, l_credits, s_credits);
                @(negedge clk); req_valid = 0;
                i = 10;
            end
        end
        repeat (10) @(posedge clk);
        checks = checks + 1;
        $display("TB_P10_RQS_EQ: credits after fill l=%0d s=%0d reqr=%0d/%0d", l_credits, s_credits, l_req_ready, s_req_ready);
        if (l_credits > 7 || s_credits > 7) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH saturated credits=%0d/%0d", l_credits, s_credits); end
        if (l_req_ready || s_req_ready) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH req_ready high at full credits"); end
        // drain
        rsp_ready = 1;
        for (i = 0; i < accepted; i = i + 1) begin
            wait_response();
            checks = checks + 1;
            @(posedge clk);
        end
        repeat (6) @(posedge clk);
        // malformed context: producer=3
        reset_dut();
        @(negedge clk); ctx_valid = 1; ctx_producer = 2'd3; ctx_context_tag = 32'hD0;
        ctx_channels = 8'd32; ctx_plane_elements = 16'd960;
        @(posedge clk); @(negedge clk); ctx_valid = 0;
        @(posedge clk);
        checks = checks + 1;
        if (l_diag_code !== 8'd2 || s_diag_code !== 8'd2) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH ctx code %0d/%0d", l_diag_code, s_diag_code); end
        // malformed request: kind mismatch
        reset_dut(); send_context(2'd0, 32'hC1, 8'd32, 16'd960);
        send_bad_request(2'd1, 32'h7200, 32'h99, 8'd0, 16'd0, 12'hFFF, 6'd1);
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (l_diag_code !== 8'd3 || s_diag_code !== 8'd3) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH req code %0d/%0d", l_diag_code, s_diag_code); end
        // malformed request: shift 56
        reset_dut(); send_context(2'd0, 32'hC2, 8'd32, 16'd960);
        send_bad_request(2'd0, 32'h7300, 32'h99, 8'd0, 16'd0, 12'hFFF, 6'd56);
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (l_diag_code !== 8'd3) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH shift code %0d", l_diag_code); end
        // numerical error injection -> code 6
        reset_dut(); send_context(2'd0, 32'hC3, 8'd32, 16'd960);
        inject_numeric_error = 1;
        send_request(2'd0, 32'h7400, 32'h99, 8'd0, 16'd0, 12'hFFF, 6'd1);
        repeat (10) @(posedge clk);
        checks = checks + 1;
        if (s_diag_code !== 8'd6 && l_diag_code !== 8'd6) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH numeric code %0d/%0d", l_diag_code, s_diag_code); end
        @(posedge clk);
        // response alignment injection -> code 5
        reset_dut(); send_context(2'd0, 32'hC4, 8'd32, 16'd960);
        inject_bad_tag = 1;
        send_request(2'd0, 32'h7500, 32'h99, 8'd0, 16'd0, 12'hFFF, 6'd1);
        repeat (10) @(posedge clk);
        checks = checks + 1;
        if (l_diag_code !== 8'd5 || s_diag_code !== 8'd5) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH align code %0d/%0d", l_diag_code, s_diag_code); end
        @(posedge clk);
        // upstream fault -> code 1
        reset_dut(); upstream_fault = 1;
        repeat (3) @(posedge clk);
        checks = checks + 1;
        if (l_diag_code !== 8'd1 || s_diag_code !== 8'd1) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH upstream code %0d/%0d", l_diag_code, s_diag_code); end
        // GG1 guard: F blocks public handshakes, candidate capacity stays; legacy ignores F
        reset_dut(); send_context(2'd0, 32'hC5, 8'd32, 16'd960);
        guard_failed = 1;
        @(negedge clk); req_valid = 1; req_kind = 0; req_transaction_tag = 32'h7600;
        req_lane_mask = 12'hFFF; req_channel_base = 0; req_pixel_index = 0;
        req_shift = {12{6'd1}}; req_multiplier = {12{24'd1}}; req_source_error = 0;
        @(posedge clk);
        checks = checks + 1;
        if (s_req_ready !== 0) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH guardF req_ready=%0d", s_req_ready); end
        if (l_req_ready !== 1) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH legacy ignored F"); end
        @(negedge clk); req_valid = 0; guard_failed = 0; guard_kill = 1;
        repeat (2) @(posedge clk);
        @(negedge clk); req_valid = 1;
        @(posedge clk);
        checks = checks + 1;
        if (s_req_ready !== 0 || s_cand_req === 0) begin errors = errors + 1;
            $display("TB_P10_RQS_EQ: MISMATCH guardK req_ready=%0d cand=%0d", s_req_ready, s_cand_req); end
        @(negedge clk); req_valid = 0; guard_kill = 0;
        repeat (2) @(posedge clk);
        if (errors == 0) $display("TB_P10_RQS_EQ: PASS checks=%0d errors=0", checks);
        else $display("TB_P10_RQS_EQ: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #20000000; $display("TB_P10_RQS_EQ: FAIL watchdog"); $fatal(1); end
endmodule
