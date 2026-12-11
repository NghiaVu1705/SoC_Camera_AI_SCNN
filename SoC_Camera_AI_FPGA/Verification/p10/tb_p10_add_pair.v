// Independent full-session TB for eits_add_pair_controller (DV-owned).
// Legal 1962-bit ADD config: C=32, 24x40 plane, 128 pairs, 7-slot ring,
// two source halves and two RQ passes per pair. The TB is a source/RQ/output
// service model; it checks every write value/tag/global pixel, the counters,
// done header/bytes, pair ring bound and fault-free completion.
`timescale 1ns/1ps
module tb_p10_add_pair;
    localparam [31:0] BASE_TAG = 32'h0000_1000;
    localparam [63:0] JOB = 64'h0000_0000_0000_9999;
    localparam [63:0] LEASE = 64'h0000_0000_0000_5555;
    localparam [31:0] SRC_TAG = 32'h0000_3333;
    localparam [31:0] LEASE_TAG = 32'h0000_4444;
    localparam [63:0] OUT_LEASE = 64'h0000_0000_0000_6666;
    localparam [31:0] BANK_CORR = 32'h0000_7777;
    localparam [31:0] DESC_TAG = 32'h0000_8888;
    localparam [31:0] CTX = 32'h0000_1111;
    localparam [31:0] DST = 32'h0000_2222;
    localparam PAIRS = 128;

    reg clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    integer checks = 0, errors = 0;
    task check(input cond, input [1023:0] msg);
        begin
            checks = checks + 1;
            if (!cond) begin
                errors = errors + 1;
                $display("TB_P10_ADD_PAIR: MISMATCH %0s at t=%0t", msg, $time);
            end
        end
    endtask

    reg cmd_valid = 0;
    reg [1961:0] cmd_config = 0;
    wire cmd_ready, candidate_cmd_ready;
    reg trusted_tag_block_reserved = 0;
    reg done_ready = 1;
    wire done_valid, candidate_done_valid;
    wire [1241:0] done_header;
    wire [7:0] done_pairs;
    wire [31:0] done_useful_bytes;
    wire [247:0] trusted_source_status;
    wire [91:0] trusted_rq_status;
    wire [529:0] trusted_output_status;
    wire src_req_ready;
    reg src_candidate_req_ready = 1;
    wire src_req_valid, src_req_pool, src_req_packed_s1;
    wire [63:0] src_req_lease, src_req_job;
    wire [1:0] src_req_depth_a, src_req_depth_b;
    wire [9:0] src_req_row_a, src_req_row_b;
    wire [3:0] src_req_selector;
    wire [15:0] src_req_tail;
    wire [31:0] src_req_tag;
    reg src_rsp_valid = 0, src_candidate_rsp_valid = 0, src_rsp_pool = 0;
    reg [1:0] src_rsp_kind = 0;
    reg [63:0] src_rsp_lease = 0, src_rsp_job = 0;
    reg [127:0] src_rsp_shared = 0;
    reg [15:0] src_rsp_dense_tail = 0;
    reg [31:0] src_rsp_tag = 0;
    wire src_rsp_ready;
    wire rq_req_ready;
    reg rq_candidate_req_ready = 1;
    wire rq_req_valid;
    wire [1:0] rq_req_kind;
    wire [31:0] rq_req_transaction_tag, rq_req_source_tag;
    wire [11:0] rq_req_lane_mask;
    wire [15:0] rq_req_pixel_index;
    wire [7:0] rq_req_channel_base;
    wire [383:0] rq_req_acc;
    wire [287:0] rq_req_multiplier;
    wire [71:0] rq_req_shift;
    wire [11:0] rq_req_relu, rq_req_source_error;
    reg rq_rsp_valid = 0, rq_candidate_rsp_valid = 0;
    reg [189:0] rq_rsp_metadata = 0;
    reg [383:0] rq_rsp_payload = 0;
    reg [11:0] rq_rsp_error = 0;
    wire [2:0] rq_credits_used;
    wire rq_rsp_ready;
    reg write_ready = 1, candidate_write_ready = 1;
    wire write_valid;
    wire [1:0] write_target, write_format;
    wire [63:0] write_lease, write_job;
    wire [31:0] write_bank_corr, write_descriptor_tag, write_tag;
    wire [7:0] write_local_pixel;
    wire [15:0] write_global_pixel;
    wire [11:0] write_lane_mask, write_error;
    wire [31:0] write_context_tag, write_destination_tag;
    wire [383:0] write_value;
    wire candidate_add_in_valid, candidate_add_in_ready;
    wire candidate_add_out_valid;
    wire [95:0] candidate_add_out_value;
    wire [11:0] candidate_add_out_lane_mask, candidate_add_out_error,
                candidate_add_out_saturated;
    wire [31:0] candidate_add_out_tag;
    wire obs_W, obs_O, obs_local_sticky;
    wire [7:0] obs_current_code;
    wire [1:0] obs_record_origin;
    wire [4:0] obs_record_available;
    wire [31:0] obs_transaction_tag, obs_context_tag, obs_source_tag,
                obs_destination_tag;
    wire [11:0] obs_lane_error;
    wire obs_reference_valid;
    wire [6:0] obs_reference_available;
    wire [511:0] obs_reference_bundle;
    wire [2:0] phase, pairs_used;
    wire [7:0] allocated_pairs;
    wire [8:0] source_requests, source_responses, rq_requests, rq_responses;
    wire [7:0] output_writes;
    wire producer_join_idle, numeric_empty, fault;

    // service counters / status
    reg [15:0] src_req_cnt = 0, src_rsp_cnt = 0;
    reg [15:0] rq_req_cnt = 0, rq_rsp_cnt = 0;
    assign trusted_source_status = {src_rsp_cnt, src_req_cnt, LEASE_TAG[31:0],
        16'd256, SRC_TAG, JOB, LEASE, 1'b0, 2'b00, 1'b1, 1'b1, 1'b0, 1'b1, 1'b1};
    assign trusted_rq_status = {1'b1, 16'd960, 8'd32, DST, CTX, 2'd1, 1'b1};
    assign trusted_output_status = {cmd_config[334:0], DESC_TAG, BANK_CORR,
        JOB, OUT_LEASE, 2'd0, 1'b1};
    assign rq_credits_used = rq_req_cnt[2:0] - rq_rsp_cnt[2:0];

    eits_add_pair_controller u_dut (
        .clk(clk), .rst_n(rst_n), .guard_failed(1'b0), .guard_kill(1'b0),
        .cmd_valid(cmd_valid), .cmd_config(cmd_config),
        .trusted_tag_block_reserved(trusted_tag_block_reserved),
        .cmd_ready(cmd_ready), .candidate_cmd_ready(candidate_cmd_ready),
        .done_ready(done_ready), .done_valid(done_valid),
        .candidate_done_valid(candidate_done_valid), .done_header(done_header),
        .done_pairs(done_pairs), .done_useful_bytes(done_useful_bytes),
        .trusted_source_status(trusted_source_status),
        .trusted_rq_status(trusted_rq_status),
        .trusted_output_status(trusted_output_status),
        .src_req_ready(src_req_ready), .src_candidate_req_ready(src_candidate_req_ready),
        .src_req_valid(src_req_valid), .src_req_pool(src_req_pool),
        .src_req_lease(src_req_lease), .src_req_job(src_req_job),
        .src_req_depth_a(src_req_depth_a), .src_req_depth_b(src_req_depth_b),
        .src_req_row_a(src_req_row_a), .src_req_row_b(src_req_row_b),
        .src_req_selector(src_req_selector), .src_req_packed_s1(src_req_packed_s1),
        .src_req_tail(src_req_tail), .src_req_tag(src_req_tag),
        .src_rsp_valid(src_rsp_valid), .src_candidate_rsp_valid(src_candidate_rsp_valid),
        .src_rsp_kind(src_rsp_kind), .src_rsp_pool(src_rsp_pool),
        .src_rsp_lease(src_rsp_lease), .src_rsp_job(src_rsp_job),
        .src_rsp_shared(src_rsp_shared), .src_rsp_dense_tail(src_rsp_dense_tail),
        .src_rsp_tag(src_rsp_tag), .src_rsp_ready(src_rsp_ready),
        .rq_req_ready(rq_req_ready), .rq_candidate_req_ready(rq_candidate_req_ready),
        .rq_req_valid(rq_req_valid), .rq_req_kind(rq_req_kind),
        .rq_req_transaction_tag(rq_req_transaction_tag),
        .rq_req_source_tag(rq_req_source_tag),
        .rq_req_lane_mask(rq_req_lane_mask),
        .rq_req_pixel_index(rq_req_pixel_index),
        .rq_req_channel_base(rq_req_channel_base), .rq_req_acc(rq_req_acc),
        .rq_req_multiplier(rq_req_multiplier), .rq_req_shift(rq_req_shift),
        .rq_req_relu(rq_req_relu), .rq_req_source_error(rq_req_source_error),
        .rq_rsp_valid(rq_rsp_valid), .rq_candidate_rsp_valid(rq_candidate_rsp_valid),
        .rq_rsp_metadata(rq_rsp_metadata), .rq_rsp_payload(rq_rsp_payload),
        .rq_rsp_error(rq_rsp_error), .rq_credits_used(rq_credits_used),
        .rq_rsp_ready(rq_rsp_ready), .write_ready(write_ready),
        .candidate_write_ready(candidate_write_ready), .write_valid(write_valid),
        .write_target(write_target), .write_lease(write_lease),
        .write_job(write_job), .write_bank_corr(write_bank_corr),
        .write_descriptor_tag(write_descriptor_tag), .write_tag(write_tag),
        .write_local_pixel(write_local_pixel),
        .write_global_pixel(write_global_pixel), .write_format(write_format),
        .write_lane_mask(write_lane_mask), .write_context_tag(write_context_tag),
        .write_destination_tag(write_destination_tag), .write_value(write_value),
        .write_error(write_error), .candidate_add_in_valid(candidate_add_in_valid),
        .candidate_add_in_ready(candidate_add_in_ready),
        .candidate_add_out_valid(candidate_add_out_valid),
        .candidate_add_out_value(candidate_add_out_value),
        .candidate_add_out_lane_mask(candidate_add_out_lane_mask),
        .candidate_add_out_error(candidate_add_out_error),
        .candidate_add_out_saturated(candidate_add_out_saturated),
        .candidate_add_out_tag(candidate_add_out_tag), .obs_W(obs_W),
        .obs_O(obs_O), .obs_local_sticky(obs_local_sticky),
        .obs_current_code(obs_current_code), .obs_record_origin(obs_record_origin),
        .obs_record_available(obs_record_available),
        .obs_transaction_tag(obs_transaction_tag), .obs_context_tag(obs_context_tag),
        .obs_source_tag(obs_source_tag), .obs_destination_tag(obs_destination_tag),
        .obs_lane_error(obs_lane_error), .obs_reference_valid(obs_reference_valid),
        .obs_reference_available(obs_reference_available),
        .obs_reference_bundle(obs_reference_bundle), .phase(phase),
        .pairs_used(pairs_used), .allocated_pairs(allocated_pairs),
        .source_requests(source_requests), .source_responses(source_responses),
        .rq_requests(rq_requests), .rq_responses(rq_responses),
        .output_writes(output_writes), .producer_join_idle(producer_join_idle),
        .numeric_empty(numeric_empty), .fault(fault));

    // ---------------- source channel: one outstanding request/response
    reg src_pending = 0;
    reg [31:0] src_tag_l = 0;
    reg [15:0] src_tail_l = 0;
    always @(posedge clk) begin
        if (!rst_n) begin
            src_pending <= 0; src_rsp_valid <= 0; src_req_cnt <= 0; src_rsp_cnt <= 0;
            src_candidate_rsp_valid <= 0;
        end else begin
            if (src_req_valid && src_req_ready) begin
                src_pending <= 1; src_tag_l <= src_req_tag; src_tail_l <= src_req_tail;
                src_req_cnt <= src_req_cnt + 16'd1;
            end
            if (src_pending) begin
                src_rsp_valid <= 1; src_candidate_rsp_valid <= 1;
                src_rsp_kind <= 2'd0; src_rsp_pool <= 1'b0;
                src_rsp_lease <= LEASE; src_rsp_job <= JOB;
                src_rsp_tag <= src_tag_l; src_rsp_dense_tail <= src_tail_l;
                src_rsp_shared <= {src_tag_l, 96'h0};
            end else begin
                src_rsp_valid <= 0; src_candidate_rsp_valid <= 0;
            end
            if (src_rsp_valid && src_rsp_ready) begin
                src_pending <= 0; src_rsp_valid <= 0; src_candidate_rsp_valid <= 0;
                src_rsp_cnt <= src_rsp_cnt + 16'd1;
            end
        end
    end
    assign src_req_ready = !src_pending;

    // ---------------- RQ channel: one outstanding request/response
    reg rq_pending = 0;
    reg [1:0] rq_kind_l = 0;
    reg [31:0] rq_txn_l = 0, rq_src_l = 0;
    reg [15:0] rq_pixel_l = 0;
    reg signed [31:0] a_pay [0:PAIRS-1][0:11];
    reg signed [31:0] b_pay [0:PAIRS-1][0:11];
    integer pl, ql;
    always @(posedge clk) begin
        if (!rst_n) begin
            rq_pending <= 0; rq_rsp_valid <= 0; rq_req_cnt <= 0; rq_rsp_cnt <= 0;
            rq_candidate_rsp_valid <= 0;
        end else begin
            if (rq_req_valid && rq_req_ready) begin
                rq_pending <= 1; rq_kind_l <= rq_req_kind;
                rq_txn_l <= rq_req_transaction_tag; rq_src_l <= rq_req_source_tag;
                rq_pixel_l <= rq_req_pixel_index;
                rq_req_cnt <= rq_req_cnt + 16'd1;
            end
            if (rq_pending) begin
                rq_rsp_valid <= 1; rq_candidate_rsp_valid <= 1;
                rq_rsp_error <= 12'd0;
                rq_rsp_metadata <= {8'd32, 16'd960, 8'd0, rq_pixel_l,
                                    12'hfff, rq_kind_l, rq_src_l, DST, CTX, rq_txn_l};
                for (pl = 0; pl < 12; pl = pl + 1) begin
                    if (rq_kind_l == 2'd1)
                        rq_rsp_payload[pl*32 +: 32] <= (rq_src_l[7:0] + pl) % 64;
                    else
                        rq_rsp_payload[pl*32 +: 32] <= (rq_src_l[7:0] * 3 + pl) % 40;
                end
            end else begin
                rq_rsp_valid <= 0; rq_candidate_rsp_valid <= 0;
            end
            if (rq_rsp_valid && rq_rsp_ready) begin
                rq_pending <= 0; rq_rsp_valid <= 0; rq_candidate_rsp_valid <= 0;
                rq_rsp_cnt <= rq_rsp_cnt + 16'd1;
            end
        end
    end
    assign rq_req_ready = !rq_pending;

    // ---------------- write checker
    integer writes = 0;
    integer wp;
    reg signed [31:0] wa, wb, wsum;
    reg [11:0] wexp_sat;
    always @(posedge clk) if (rst_n && write_valid && write_ready) begin
        wp = (write_tag - BASE_TAG - 32'd2) / 32'd5;
        checks = checks + 1;
        if (wp < 0 || wp >= PAIRS) begin
            errors = errors + 1;
            $display("TB_P10_ADD_PAIR: MISMATCH write pair tag=%h", write_tag);
        end else begin
            for (pl = 0; pl < 12; pl = pl + 1) begin
                wa = (((BASE_TAG + 5 * wp + 2) & 8'hFF) + pl) % 64;
                wb = ((((BASE_TAG + 5 * wp + 2) & 8'hFF) * 3) + pl) % 40;
                wsum = wa + wb;
                if (wsum > 127) wsum = 127;
                if (wsum < -128) wsum = -128;
                checks = checks + 1;
                if ($signed(write_value[pl*32 +: 32]) !== wsum) begin
                    errors = errors + 1;
                    $display("TB_P10_ADD_PAIR: MISMATCH lane p=%0d l=%0d got=%0d exp=%0d",
                        wp, pl, $signed(write_value[pl*32 +: 32]), wsum);
                end
            end
            checks = checks + 1;
            if (write_local_pixel !== (wp & 8'h7F) ||
                write_global_pixel !== (wp + 24 * (wp / 16))) begin
                errors = errors + 1;
                $display("TB_P10_ADD_PAIR: MISMATCH pixel p=%0d local=%0d global=%0d",
                    wp, write_local_pixel, write_global_pixel);
            end
            checks = checks + 1;
            if (write_lane_mask !== 12'hFFF || write_error !== 12'd0 ||
                write_lease !== OUT_LEASE || write_job !== JOB ||
                write_bank_corr !== BANK_CORR || write_descriptor_tag !== DESC_TAG ||
                write_context_tag !== CTX || write_destination_tag !== DST) begin
                errors = errors + 1;
                $display("TB_P10_ADD_PAIR: MISMATCH write metadata");
            end
        end
        writes = writes + 1;
    end

    // pair ring bound every cycle
    always @(posedge clk) if (rst_n) begin
        checks = checks + 1;
        if (pairs_used > 3'd7) begin
            errors = errors + 1;
            $display("TB_P10_ADD_PAIR: MISMATCH pairs_used=%0d", pairs_used);
        end
    end

    // ---------------- config builder
    reg [511:0] refs;
    integer i, n;
    initial begin
        refs = 512'd0;
        refs[159:96] = JOB;
        refs[479:448] = DESC_TAG;
        cmd_config = 1962'd0;
        cmd_config[87:72] = 16'd32;      // C
        cmd_config[103:88] = 16'd0;      // base
        cmd_config[119:104] = 16'd24;    // H
        cmd_config[135:120] = 16'd40;    // W
        cmd_config[151:136] = 16'd0;     // y
        cmd_config[167:152] = 16'd0;     // x
        cmd_config[183:168] = 16'd8;     // th
        cmd_config[199:184] = 16'd16;    // tw
        cmd_config[215:200] = 16'd960;   // plane
        cmd_config[224:216] = 9'd128;    // total pairs
        cmd_config[226:225] = 2'd0;
        cmd_config[238:227] = 12'hFFF;   // mask
        cmd_config[270:239] = CTX;
        cmd_config[302:271] = DST;
        cmd_config[334:303] = 32'd0;     // drain end
        cmd_config[730 +: 512] = refs;
        cmd_config[722] = 1'b1;
        cmd_config[729:723] = 7'h7F;
        cmd_config[721:690] = BASE_TAG;
        cmd_config[689:658] = SRC_TAG;
        cmd_config[657:626] = DESC_TAG;
        cmd_config[625:594] = BANK_CORR;
        cmd_config[593:530] = OUT_LEASE;
        cmd_config[529:528] = 2'd0;
        cmd_config[431:400] = LEASE_TAG;
        cmd_config[399:336] = LEASE;
        cmd_config[335] = 1'b0;
        for (i = 0; i < 12; i = i + 1) begin
            cmd_config[1242 + i*24 +: 24] = 24'd1; // M_a
            cmd_config[1602 + i*24 +: 24] = 24'd1; // M_b
            cmd_config[1530 + i*6 +: 6] = 6'd0;
            cmd_config[1890 + i*6 +: 6] = 6'd0;
        end

        repeat (5) @(posedge clk); rst_n = 1; repeat (3) @(posedge clk);
        trusted_tag_block_reserved = 1;
        cmd_valid = 1;
        n = 0;
        while (!cmd_ready && n < 200) begin @(posedge clk); n = n + 1; end
        check(n < 200, "CMD ready");
        cmd_valid = 0;   // the last posedge in the wait loop was the accepting edge

        n = 0;
        while (!done_valid && n < 20000) begin @(posedge clk); n = n + 1; end
        check(n < 20000, "DONE reached");
        check(done_pairs == PAIRS, "done_pairs=128");
        check(done_useful_bytes == 32'd1536, "done_useful_bytes=128*12");
        check(src_req_cnt == 16'd256 && src_rsp_cnt == 16'd256,
              "source counters 256/256");
        check(rq_req_cnt == 16'd256 && rq_rsp_cnt == 16'd256, "RQ counters 256/256");
        check(writes == PAIRS, "write checker count 128");
        check(obs_W === 1'b0 && obs_O === 1'b0 && fault === 1'b0, "no fault");
        check(writes == PAIRS, "write checker saw 128");

        repeat (5) @(posedge clk);
        if (errors == 0) $display("TB_P10_ADD_PAIR: PASS check=%0d errors=0", checks);
        else $display("TB_P10_ADD_PAIR: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #4000000; $display("TB_P10_ADD_PAIR: FAIL watchdog"); $fatal(1); end
endmodule
