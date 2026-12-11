// Self-checking unit TB for eits_lif_state_store (legacy wrapper, LEGACY=1)
// and eits_lif_state_store_guarded (GLOBAL_GUARD=GG, LEGACY=0).
// Covers A3.2/A5.7: BEGIN cold/warm, 5760-vector ordering, COMMIT, errors
// 1..5, ABORT/INVALIDATE, bad read/update diagnostics, GG=0/GG=1 freeze.
// Uses the installed Gowin DPB model (prim_sim.v) with GSR released.
`timescale 1ns/1ps
module tb_eits_lif_state_store #(
    parameter GG = 0,
    parameter LEGACY = 0
);
    reg clk = 0, rst_n = 0;
    reg cmd_valid = 0;
    wire cmd_ready;
    reg [1:0] cmd_op = 0;
    reg [31:0] cmd_tag = 0, cmd_epoch = 0;
    reg [63:0] cmd_frame = 0;
    reg cmd_force_cold = 0;
    wire cmd_reply_valid;
    reg cmd_reply_ready = 0;
    wire [1:0] cmd_reply_op;
    wire [31:0] cmd_reply_tag;
    wire [2:0] cmd_reply_error;
    wire cmd_reply_warm;
    reg req_valid = 0;
    wire req_ready;
    reg [2:0] req_group = 0;
    reg [9:0] req_pixel = 0;
    reg [31:0] req_tag = 0;
    wire old_valid;
    reg old_ready = 0;
    wire [191:0] old_state;
    wire [2:0] old_group;
    wire [9:0] old_pixel;
    wire [31:0] old_tag;
    wire [11:0] old_tail_mask;
    wire old_state_valid;
    reg update_valid = 0;
    wire update_ready;
    reg [191:0] update_state = 0;
    reg [31:0] update_tag = 0;
    reg [11:0] update_error = 0;
    wire global_state_valid, transaction_active, transaction_warm;
    wire [12:0] completed_vectors;
    wire fault;
    reg guard_failed = 0, guard_kill = 0;
    wire obs_W, obs_O, obs_local_sticky;
    wire [7:0] obs_current_code;
    wire [1:0] obs_record_origin;
    wire [4:0] obs_record_available;
    wire [31:0] obs_transaction_tag, obs_context_tag, obs_source_tag, obs_destination_tag;
    wire [11:0] obs_lane_error;
    wire candidate_cmd_capacity, candidate_cmd_ready, candidate_cmd_fire, candidate_cancel_fire;
    wire candidate_req_ready, candidate_old_valid, candidate_update_ready;
    wire observed_bad_command, observed_bad_read, observed_bad_update;
    wire [2:0] observed_command_error;
    wire owner_active;
    wire [31:0] owner_epoch;
    wire [63:0] owner_frame;
    wire [1:0] owner_phase;
    wire [12:0] owner_completed;
    wire [63:0] candidate_native_a_ce, candidate_native_b_ce;
    wire [639:0] candidate_native_a_row, candidate_native_b_row;
    wire [1023:0] candidate_native_b_write_data;

    integer errors = 0, checks = 0, rnd = 0;
    integer i, j, g, p, to;
    reg [31:0] tagv;

    always #5 clk = ~clk;
    GSR GSR (.GSRI(1'b1));

    generate
        if (LEGACY) begin : g_legacy
            eits_lif_state_store u_dut (
                .clk(clk), .rst_n(rst_n),
                .cmd_valid(cmd_valid), .cmd_ready(cmd_ready),
                .cmd_op(cmd_op), .cmd_tag(cmd_tag), .cmd_epoch(cmd_epoch),
                .cmd_frame(cmd_frame), .cmd_force_cold(cmd_force_cold),
                .cmd_reply_valid(cmd_reply_valid), .cmd_reply_ready(cmd_reply_ready),
                .cmd_reply_op(cmd_reply_op), .cmd_reply_tag(cmd_reply_tag),
                .cmd_reply_error(cmd_reply_error), .cmd_reply_warm(cmd_reply_warm),
                .req_valid(req_valid), .req_ready(req_ready),
                .req_group(req_group), .req_pixel(req_pixel), .req_tag(req_tag),
                .old_valid(old_valid), .old_ready(old_ready), .old_state(old_state),
                .old_group(old_group), .old_pixel(old_pixel), .old_tag(old_tag),
                .old_tail_mask(old_tail_mask), .old_state_valid(old_state_valid),
                .update_valid(update_valid), .update_ready(update_ready),
                .update_state(update_state), .update_tag(update_tag),
                .update_error(update_error),
                .global_state_valid(global_state_valid),
                .transaction_active(transaction_active),
                .transaction_warm(transaction_warm),
                .completed_vectors(completed_vectors), .fault(fault));
            assign obs_W = 1'b0;
            assign obs_O = 1'b0;
            assign obs_local_sticky = 1'b0;
            assign obs_current_code = 8'd0;
            assign obs_record_origin = 2'd0;
            assign obs_record_available = 5'd0;
            assign obs_transaction_tag = 32'd0;
            assign obs_context_tag = 32'd0;
            assign obs_source_tag = 32'd0;
            assign obs_destination_tag = 32'd0;
            assign obs_lane_error = 12'd0;
            assign candidate_cmd_capacity = 1'b0;
            assign candidate_cmd_ready = 1'b0;
            assign candidate_cmd_fire = 1'b0;
            assign candidate_cancel_fire = 1'b0;
            assign candidate_req_ready = 1'b0;
            assign candidate_old_valid = 1'b0;
            assign candidate_update_ready = 1'b0;
            assign observed_bad_command = 1'b0;
            assign observed_bad_read = 1'b0;
            assign observed_bad_update = 1'b0;
            assign observed_command_error = 3'd0;
            assign owner_active = 1'b0;
            assign owner_epoch = 32'd0;
            assign owner_frame = 64'd0;
            assign owner_phase = 2'd0;
            assign owner_completed = 13'd0;
            assign candidate_native_a_ce = 64'd0;
            assign candidate_native_b_ce = 64'd0;
            assign candidate_native_a_row = 640'd0;
            assign candidate_native_b_row = 640'd0;
            assign candidate_native_b_write_data = 1024'd0;
        end else begin : g_guarded
            eits_lif_state_store_guarded #(.GLOBAL_GUARD(GG)) u_dut (
                .clk(clk), .rst_n(rst_n),
                .cmd_valid(cmd_valid), .cmd_ready(cmd_ready),
                .cmd_op(cmd_op), .cmd_tag(cmd_tag), .cmd_epoch(cmd_epoch),
                .cmd_frame(cmd_frame), .cmd_force_cold(cmd_force_cold),
                .cmd_reply_valid(cmd_reply_valid), .cmd_reply_ready(cmd_reply_ready),
                .cmd_reply_op(cmd_reply_op), .cmd_reply_tag(cmd_reply_tag),
                .cmd_reply_error(cmd_reply_error), .cmd_reply_warm(cmd_reply_warm),
                .req_valid(req_valid), .req_ready(req_ready),
                .req_group(req_group), .req_pixel(req_pixel), .req_tag(req_tag),
                .old_valid(old_valid), .old_ready(old_ready), .old_state(old_state),
                .old_group(old_group), .old_pixel(old_pixel), .old_tag(old_tag),
                .old_tail_mask(old_tail_mask), .old_state_valid(old_state_valid),
                .update_valid(update_valid), .update_ready(update_ready),
                .update_state(update_state), .update_tag(update_tag),
                .update_error(update_error),
                .global_state_valid(global_state_valid),
                .transaction_active(transaction_active),
                .transaction_warm(transaction_warm),
                .completed_vectors(completed_vectors), .fault(fault),
                .guard_failed(guard_failed), .guard_kill(guard_kill),
                .obs_W(obs_W), .obs_O(obs_O), .obs_local_sticky(obs_local_sticky),
                .obs_current_code(obs_current_code),
                .obs_record_origin(obs_record_origin),
                .obs_record_available(obs_record_available),
                .obs_transaction_tag(obs_transaction_tag),
                .obs_context_tag(obs_context_tag),
                .obs_source_tag(obs_source_tag),
                .obs_destination_tag(obs_destination_tag),
                .obs_lane_error(obs_lane_error),
                .candidate_cmd_capacity(candidate_cmd_capacity),
                .candidate_cmd_ready(candidate_cmd_ready),
                .candidate_cmd_fire(candidate_cmd_fire),
                .candidate_cancel_fire(candidate_cancel_fire),
                .candidate_req_ready(candidate_req_ready),
                .candidate_old_valid(candidate_old_valid),
                .candidate_update_ready(candidate_update_ready),
                .observed_bad_command(observed_bad_command),
                .observed_bad_read(observed_bad_read),
                .observed_bad_update(observed_bad_update),
                .observed_command_error(observed_command_error),
                .owner_active(owner_active), .owner_epoch(owner_epoch),
                .owner_frame(owner_frame), .owner_phase(owner_phase),
                .owner_completed(owner_completed),
                .candidate_native_a_ce(candidate_native_a_ce),
                .candidate_native_b_ce(candidate_native_b_ce),
                .candidate_native_a_row(candidate_native_a_row),
                .candidate_native_b_row(candidate_native_b_row),
                .candidate_native_b_write_data(candidate_native_b_write_data));
        end
    endgenerate

    function [15:0] fval;
        input integer fr;
        input integer gg;
        input integer px;
        input integer lane;
        integer ch;
        begin
            ch = 12*gg + lane;
            fval = (fr*977 + px*13 + ch*37 + (ch*ch)) & 16'hffff;
        end
    endfunction

    function [191:0] mkstate;
        input integer fr;
        input integer gg;
        input integer px;
        integer lane;
        begin
            mkstate = 192'd0;
            for (lane = 0; lane < 12; lane = lane + 1) begin
                if (!((gg == 5) && (lane > 3)))
                    mkstate[lane*16 +: 16] = fval(fr, gg, px, lane);
            end
        end
    endfunction

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; cmd_valid = 0; req_valid = 0; update_valid = 0;
            cmd_reply_ready = 0; old_ready = 0; guard_failed = 0; guard_kill = 0;
            repeat (3) @(posedge clk); @(negedge clk); rst_n = 1; repeat (2) @(posedge clk);
        end
    endtask

    task fail_msg(input [1023:0] msg);
        begin
            errors = errors + 1;
            $display("TB_LIF: MISMATCH %0s", msg);
        end
    endtask

    // exp_reply=1: legal command (or GG0 diagnostic) must produce a reply.
    // exp_reply=0: GG1 malformed command must not be admitted or replied.
    task send_cmd(input [1:0] op, input [31:0] tag, input [31:0] epoch,
                  input [63:0] frame, input force_cold, input [2:0] exp_err,
                  input exp_warm, input exp_reply);
        integer w;
        begin
            @(negedge clk);
            cmd_valid = 1; cmd_op = op; cmd_tag = tag; cmd_epoch = epoch;
            cmd_frame = frame; cmd_force_cold = force_cold;
            #1;
            if ((!LEGACY) && (GG == 1) && !exp_reply) begin
                checks = checks + 1;
                if (cmd_ready !== 1'b0) fail_msg("GG1 malformed cmd_ready");
                @(posedge clk);
                @(negedge clk); cmd_valid = 0;
                checks = checks + 1;
                if (!obs_local_sticky) fail_msg("GG1 malformed not sticky");
                checks = checks + 1;
                if (cmd_reply_valid !== 1'b0) fail_msg("GG1 malformed reply");
            end else begin
                w = 0;
                while ((cmd_ready !== 1'b1) && (w < 30)) begin @(posedge clk); w = w + 1; end
                checks = checks + 1;
                if (cmd_ready !== 1'b1) begin
                    fail_msg("cmd_ready timeout");
                    cmd_valid = 0;
                end else begin
                    @(posedge clk); @(negedge clk); cmd_valid = 0;
                    w = 0;
                    while ((cmd_reply_valid !== 1'b1) && (w < 30)) begin
                        @(posedge clk); w = w + 1;
                    end
                    @(negedge clk);
                    checks = checks + 1;
                    if (cmd_reply_valid !== 1'b1) fail_msg("cmd reply timeout");
                    else begin
                        checks = checks + 1;
                        if (cmd_reply_op !== op) fail_msg("cmd reply op");
                        checks = checks + 1;
                        if (cmd_reply_tag !== tag) fail_msg("cmd reply tag");
                        checks = checks + 1;
                        if (cmd_reply_error !== exp_err) begin
                            $display("TB_LIF: cmd op=%0d err=%0d exp=%0d", op, cmd_reply_error, exp_err);
                            fail_msg("cmd reply error");
                        end
                        checks = checks + 1;
                        if (cmd_reply_warm !== exp_warm) fail_msg("cmd reply warm");
                        repeat ($unsigned($random(rnd)) % 3) @(negedge clk);
                        checks = checks + 1;
                        if (cmd_reply_valid !== 1'b1) fail_msg("cmd reply not held");
                        cmd_reply_ready = 1; @(posedge clk); @(negedge clk);
                        cmd_reply_ready = 0;
                    end
                end
            end
        end
    endtask

    task do_vector(input integer gg, input integer px, input [31:0] tag,
                   input integer old_frame, input warm, input integer en_update);
        integer w, lane;
        reg [15:0] exp16;
        begin
            @(negedge clk);
            req_valid = 1; req_group = gg[2:0]; req_pixel = px[9:0]; req_tag = tag;
            #1;
            w = 0;
            while ((req_ready !== 1'b1) && (w < 20)) begin @(posedge clk); w = w + 1; end
            checks = checks + 1;
            if (req_ready !== 1'b1) fail_msg("req_ready timeout");
            @(posedge clk); @(negedge clk); req_valid = 0;
            w = 0;
            while ((old_valid !== 1'b1) && (w < 20)) begin @(posedge clk); w = w + 1; end
            checks = checks + 1;
            if (old_valid !== 1'b1) fail_msg("old_valid timeout");
            else begin
                checks = checks + 1;
                if (old_group !== gg[2:0]) fail_msg("old_group");
                checks = checks + 1;
                if (old_pixel !== px[9:0]) fail_msg("old_pixel");
                checks = checks + 1;
                if (old_tag !== tag) fail_msg("old_tag");
                checks = checks + 1;
                if (old_tail_mask !== ((gg == 5) ? 12'h00f : 12'hfff))
                    fail_msg("old_tail_mask");
                checks = checks + 1;
                if (old_state_valid !== warm) fail_msg("old_state_valid");
                for (lane = 0; lane < 12; lane = lane + 1) begin
                    checks = checks + 1;
                    exp16 = 16'd0;
                    if (warm && !((gg == 5) && (lane > 3)))
                        exp16 = fval(old_frame, gg, px, lane);
                    if (old_state[lane*16 +: 16] !== exp16) begin
                        $display("TB_LIF: old g=%0d p=%0d l=%0d got=%h exp=%h",
                                 gg, px, lane, old_state[lane*16 +: 16], exp16);
                        fail_msg("old_state");
                    end
                end
                repeat ($unsigned($random(rnd)) % 2) @(negedge clk);
                old_ready = 1; @(posedge clk); @(negedge clk); old_ready = 0;
            end
            if (!en_update) begin
                @(negedge clk);
            end else begin
            repeat ($unsigned($random(rnd)) % 2) @(negedge clk);
            @(negedge clk);
            update_valid = 1; update_state = mkstate(old_frame + 1, gg, px);
            update_tag = tag; update_error = 12'd0;
            #1;
            w = 0;
            while ((update_ready !== 1'b1) && (w < 20)) begin @(posedge clk); w = w + 1; end
            checks = checks + 1;
            if (update_ready !== 1'b1) fail_msg("update_ready timeout");
            @(posedge clk); @(negedge clk); update_valid = 0;
            end
        end
    endtask

    task do_full_frame(input integer frame_id, input integer old_frame, input warm);
        integer vg, vp;
        begin
            tagv = 32'hA0000000 + (frame_id << 8);
            for (vg = 0; vg < 6; vg = vg + 1) begin
                for (vp = 0; vp < 960; vp = vp + 1) begin
                    do_vector(vg, vp, tagv + vg*960 + vp, old_frame, warm, 1);
                end
                checks = checks + 1;
                if (completed_vectors !== ((vg + 1) * 960))
                    fail_msg("completed_vectors group boundary");
            end
            checks = checks + 1;
            if (completed_vectors !== 13'd5760) fail_msg("completed_vectors final");
        end
    endtask

    task do_partial(input integer frame_id, input integer old_frame, input integer count);
        integer vg, vp, n;
        begin
            n = 0;
            tagv = 32'hB0000000 + (frame_id << 8);
            for (vg = 0; (vg < 6) && (n < count); vg = vg + 1)
                for (vp = 0; (vp < 960) && (n < count); vp = vp + 1) begin
                    do_vector(vg, vp, tagv + n, old_frame, 0, 1);
                    n = n + 1;
                end
            checks = checks + 1;
            if (completed_vectors !== count[12:0]) fail_msg("partial completed");
        end
    endtask

    task bad_read(input integer gg, input integer px);
        integer w;
        begin
            @(negedge clk);
            req_valid = 1; req_group = gg[2:0]; req_pixel = px[9:0]; req_tag = 32'hdead;
            @(posedge clk);
            checks = checks + 1;
            if (fault !== 1'b1) fail_msg("bad read not fault");
            checks = checks + 1;
            if (!LEGACY && (observed_bad_read !== 1'b1)) fail_msg("bad read obs");
            @(negedge clk); req_valid = 0;
            repeat (2) @(posedge clk);
            checks = checks + 1;
            if (!LEGACY && !obs_local_sticky) fail_msg("bad read not sticky");
            checks = checks + 1;
            if (cmd_ready !== 1'b0) fail_msg("bad read cmd_ready");
        end
    endtask

    task bad_update(input [31:0] tag, input [11:0] err);
        integer w;
        begin
            @(negedge clk);
            update_valid = 1; update_state = 192'h1234; update_tag = tag; update_error = err;
            @(posedge clk);
            checks = checks + 1;
            if (fault !== 1'b1) fail_msg("bad update not fault");
            checks = checks + 1;
            if (!LEGACY && !observed_bad_update) fail_msg("bad update obs");
            @(negedge clk); update_valid = 0;
            repeat (2) @(posedge clk);
            checks = checks + 1;
            if (!LEGACY && !obs_local_sticky) fail_msg("bad update not sticky");
        end
    endtask

    initial begin
        rnd = 32'h1234_5678;
        $display("TB_LIF: enter GG=%0d LEGACY=%0d", GG, LEGACY);
        reset_dut();
        // idle state
        checks = checks + 1;
        if (cmd_ready !== 1'b1 || transaction_active !== 1'b0 ||
            global_state_valid !== 1'b0 || completed_vectors !== 13'd0 || fault !== 1'b0)
            fail_msg("idle state");
        // ---- A: cold frame 100, commit, warm frame 101, commit ----
        send_cmd(2'd0, 32'h0100, 32'd7, 64'd100, 1'b0, 3'd0, 1'b0, 1'b1);
        checks = checks + 1;
        if (transaction_active !== 1'b1 || transaction_warm !== 1'b0 ||
            global_state_valid !== 1'b0) fail_msg("begin cold status");
        do_full_frame(100, 99, 1'b0);
        send_cmd(2'd1, 32'h0101, 32'd7, 64'd100, 1'b0, 3'd0, 1'b0, 1'b1);
        checks = checks + 1;
        if (transaction_active !== 1'b0 || global_state_valid !== 1'b1 ||
            completed_vectors !== 13'd5760) fail_msg("commit cold status");
        send_cmd(2'd0, 32'h0102, 32'd7, 64'd101, 1'b0, 3'd0, 1'b1, 1'b1);
        checks = checks + 1;
        if (transaction_active !== 1'b1 || transaction_warm !== 1'b1 ||
            global_state_valid !== 1'b0) fail_msg("begin warm status");
        do_full_frame(101, 100, 1'b1);
        send_cmd(2'd1, 32'h0103, 32'd7, 64'd101, 1'b0, 3'd0, 1'b1, 1'b1);
        checks = checks + 1;
        if (global_state_valid !== 1'b1) fail_msg("commit warm status");
        // forced cold cancels warm even with contiguous identity
        send_cmd(2'd0, 32'h0104, 32'd7, 64'd102, 1'b1, 3'd0, 1'b0, 1'b1);
        checks = checks + 1;
        if (transaction_warm !== 1'b0) fail_msg("force cold warm bit");
        do_partial(102, 101, 3);
        send_cmd(2'd2, 32'h0105, 32'd0, 64'd0, 1'b0, 3'd0, 1'b0, 1'b1);
        checks = checks + 1;
        if (transaction_active !== 1'b0 || global_state_valid !== 1'b0)
            fail_msg("abort did not invalidate");
        // BEGIN identity after abort: same epoch/frame 102 is non-increasing
        send_cmd(2'd0, 32'h0106, 32'd7, 64'd102, 1'b0, 3'd2, 1'b0, (GG == 0 || LEGACY));
        reset_dut();
        // ---- identity error after a clean abort ----
        send_cmd(2'd0, 32'h0200, 32'd7, 64'd200, 1'b0, 3'd0, 1'b0, 1'b1);
        send_cmd(2'd2, 32'h0201, 32'd0, 64'd0, 1'b0, 3'd0, 1'b0, 1'b1);
        send_cmd(2'd0, 32'h0202, 32'd7, 64'd200, 1'b0, 3'd2, 1'b0, (GG == 0 || LEGACY));
        reset_dut();
        // ---- error 3: COMMIT without owner ----
        send_cmd(2'd1, 32'h0300, 32'd7, 64'd300, 1'b0, 3'd3, 1'b0, (GG == 0 || LEGACY));
        reset_dut();
        // ---- error 4: COMMIT owner mismatch ----
        send_cmd(2'd0, 32'h0400, 32'd7, 64'd301, 1'b0, 3'd0, 1'b0, 1'b1);
        send_cmd(2'd1, 32'h0401, 32'd8, 64'd301, 1'b0, 3'd4, 1'b0, (GG == 0 || LEGACY));
        reset_dut();
        // ---- error 5: COMMIT incomplete ----
        send_cmd(2'd0, 32'h0500, 32'd7, 64'd302, 1'b0, 3'd0, 1'b0, 1'b1);
        do_partial(302, 301, 5);
        send_cmd(2'd1, 32'h0501, 32'd7, 64'd302, 1'b0, 3'd5, 1'b0, (GG == 0 || LEGACY));
        reset_dut();
        // ---- error 1: BEGIN while active (GG0 diagnostic) ----
        send_cmd(2'd0, 32'h0600, 32'd7, 64'd400, 1'b0, 3'd0, 1'b0, 1'b1);
        send_cmd(2'd0, 32'h0601, 32'd7, 64'd401, 1'b0, 3'd1, 1'b0, (GG == 0 || LEGACY));
        reset_dut();
        // ---- bad read index ----
        send_cmd(2'd0, 32'h0700, 32'd7, 64'd500, 1'b0, 3'd0, 1'b0, 1'b1);
        bad_read(1, 0);
        reset_dut();
        // ---- bad update tag ----
        send_cmd(2'd0, 32'h0800, 32'd7, 64'd501, 1'b0, 3'd0, 1'b0, 1'b1);
        do_partial(501, 500, 1);
        tagv = 32'hB0000000 + (32'd501 << 8);
        do_vector(0, 1, tagv + 1, 500, 1'b0, 0);
        bad_update(32'h9999, 12'd0);
        reset_dut();
        // ---- bad update lane error ----
        send_cmd(2'd0, 32'h0900, 32'd7, 64'd502, 1'b0, 3'd0, 1'b0, 1'b1);
        do_partial(502, 501, 1);
        tagv = 32'hB0000000 + (32'd502 << 8);
        do_vector(0, 1, tagv + 1, 501, 1'b0, 0);
        bad_update(tagv + 1, 12'h001);
        reset_dut();
        // ---- INVALIDATE mid-frame ----
        send_cmd(2'd0, 32'h0A00, 32'd7, 64'd600, 1'b0, 3'd0, 1'b0, 1'b1);
        do_partial(600, 599, 2);
        send_cmd(2'd3, 32'h0A01, 32'd0, 64'd0, 1'b0, 3'd0, 1'b0, 1'b1);
        checks = checks + 1;
        if (transaction_active !== 1'b0 || global_state_valid !== 1'b0)
            fail_msg("invalidate did not clear");
        reset_dut();
        // ---- GG1-only guard freeze checks ----
        if ((!LEGACY) && (GG == 1)) begin
            send_cmd(2'd0, 32'h0B00, 32'd7, 64'd700, 1'b0, 3'd0, 1'b0, 1'b1);
            do_partial(700, 699, 2);
            guard_failed = 1;
            repeat (2) @(posedge clk);
            @(negedge clk);
            checks = checks + 1;
            if (cmd_ready !== 1'b0 || transaction_active !== 1'b0 ||
                global_state_valid !== 1'b0) fail_msg("guard F not freezing");
            guard_failed = 0;
            repeat (2) @(posedge clk);
            @(negedge clk);
            checks = checks + 1;
            if (transaction_active !== 1'b1) fail_msg("guard F no resume");
            guard_kill = 1;
            repeat (2) @(posedge clk);
            @(negedge clk);
            checks = checks + 1;
            if (old_valid !== 1'b0 || update_ready !== 1'b0 || cmd_ready !== 1'b0)
                fail_msg("guard K not gating");
            checks = checks + 1;
            if (global_state_valid !== 1'b0) fail_msg("guard K map valid");
            reset_dut();
        end
        if (errors == 0)
            $display("TB_LIF: PASS checks=%0d errors=0 (GG=%0d LEGACY=%0d)", checks, GG, LEGACY);
        else
            $display("TB_LIF: FAIL checks=%0d errors=%0d (GG=%0d LEGACY=%0d)", checks, errors, GG, LEGACY);
        $finish;
    end

    initial begin
        #50000000;
        $display("TB_LIF: FAIL watchdog");
        $fatal(1);
    end
endmodule
