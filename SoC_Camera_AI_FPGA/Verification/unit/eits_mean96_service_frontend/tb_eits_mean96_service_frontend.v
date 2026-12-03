// Self-checking full-session TB for eits_mean96_service_frontend.
// Drives one legal Mean96 session: 8 groups x 36 pixels, 432 dense beats,
// 288 mean inputs, 8 mean outputs, 96 stores, publication, source done,
// release and result. The model side is an independent protocol responder; the
// TB checks every count, tag and the exact Result record, then injects malformed
// Begin/Certificate packets to prove the documented fault path.
`timescale 1ns/1ps
module tb_eits_mean96_service_frontend;
    localparam [2279:0] ZERO = 2280'd0;
    reg clk = 0, rst_n = 0, enable = 0;
    integer checks = 0, errors = 0;
    integer dense_req = 0, dense_rsp = 0, ctl_req = 0, ctl_rsp = 0;
    integer mean_in = 0, mean_out = 0, stores = 0, pubs = 0, results = 0;
    integer i;
    reg [31:0] seed = 32'h1234_abcd;

    // Begin record pieces
    reg [63:0] job_id = 64'h0000_0000_0000_00A5;
    reg [63:0] registry_ref = 64'hDEAD_BEEF_0000_0001;
    reg [31:0] dense_base = 32'h0000_1000;
    reg [31:0] mean_base = 32'h0000_2000;
    reg [31:0] transaction = 32'h1234_5678;
    reg [1663:0] identity;
    reg [224:0] source;
    reg [224:0] destination;
    reg [2279:0] begin_record;
    reg [2279:0] certificate_begin;
    reg [15:0] facts = 16'h6fff;
    reg [15:0] expected_facts_after_pub = 16'h77bf;

    // DUT inputs
    reg begin_valid = 0;
    reg certificate_valid = 1;
    reg hub_candidate_ctl_ready = 1;
    reg hub_candidate_ctl_rsp_valid = 0;
    reg [1:0] hub_ctl_rsp_type = 0;
    reg hub_ctl_rsp_pool = 0;
    reg [1:0] hub_ctl_rsp_kind = 0;
    reg [63:0] hub_ctl_rsp_lease = 0, hub_ctl_rsp_job = 0;
    reg [31:0] hub_ctl_rsp_corr = 0;
    reg hub_candidate_dense_req_ready = 1;
    reg hub_candidate_rsp_valid = 0;
    reg [1:0] hub_rsp_kind = 0;
    reg hub_rsp_pool = 0;
    reg [63:0] hub_rsp_lease = 0, hub_rsp_job = 0;
    reg [127:0] hub_rsp_shared = 128'h0202_0202_0202_0202_0202_0202_0202_0202;
    reg [15:0] hub_rsp_dense_tail_valid = 16'hffff;
    reg [31:0] hub_rsp_tag = 0;
    reg hub_packet_fault_now = 0, hub_local_fault_sticky = 0, hub_observed_collision = 0;
    reg mean_candidate_in_ready = 1;
    reg mean_candidate_out_valid = 0;
    reg [1:0] mean_out_kind = 0;
    reg [95:0] mean_out_value = {12{8'h03}};
    reg [11:0] mean_out_lane_mask = 12'hfff;
    reg [11:0] mean_out_error = 0;
    reg [31:0] mean_out_tag = 0;
    reg [5:0] mean_out_count = 6'd36;
    reg mean_packet_fault_now = 0, mean_local_fault_sticky = 0;
    reg store_ready = 1;
    reg store_packet_fault_now = 0, store_observed_collision = 0;
    reg publication_ready = 1, publication_packet_fault_now = 0;
    reg result_ready = 1, result_packet_fault_now = 0;
    reg guard_failed = 0, guard_kill = 0;

    // DUT outputs
    wire candidate_begin_ready, begin_ready;
    wire hub_ctl_valid;
    wire [1:0] hub_ctl_op;
    wire hub_ctl_pool;
    wire [1:0] hub_ctl_kind;
    wire [63:0] hub_ctl_lease, hub_ctl_job;
    wire [31:0] hub_ctl_corr;
    wire [15:0] hub_ctl_expected_rsp;
    wire [31:0] hub_ctl_base_tag;
    wire [3:0] hub_ctl_dw_oh;
    wire [4:0] hub_ctl_dw_ow;
    wire hub_ctl_dw_sh2, hub_ctl_dw_sw2;
    wire [11:0] hub_ctl_dw_tail_valid;
    wire hub_ctl_stem_gray, hub_ctl_ocr_edge8, hub_ctl_dense_packed_s1;
    wire hub_ctl_rsp_ready;
    wire hub_dense_req_valid;
    wire hub_dense_req_pool;
    wire [63:0] hub_dense_req_lease, hub_dense_req_job;
    wire [1:0] hub_dense_req_depth_a, hub_dense_req_depth_b;
    wire [9:0] hub_dense_req_row_a, hub_dense_req_row_b;
    wire [3:0] hub_dense_req_selector;
    wire hub_dense_req_packed_s1;
    wire [15:0] hub_dense_req_tail_valid;
    wire [31:0] hub_dense_req_tag;
    wire hub_rsp_ready;
    wire mean_in_valid;
    wire [1:0] mean_in_kind;
    wire mean_in_first, mean_in_last;
    wire [5:0] mean_in_sample_index;
    wire [95:0] mean_in_value;
    wire [11:0] mean_in_lane_mask, mean_in_source_error;
    wire [31:0] mean_in_tag;
    wire mean_out_ready;
    wire candidate_store_valid, store_valid;
    wire [1929:0] store_record;
    wire candidate_publication_valid, publication_valid;
    wire [1984:0] publication_record;
    wire candidate_result_valid, result_valid;
    wire [2285:0] result_record;
    wire parent_cause, parent_observed_cause, fault, kill;
    wire diagnostic_valid;
    wire [3543:0] diagnostic_record;

    always #5 clk = ~clk;

    eits_mean96_service_frontend u_dut (
        .clk(clk), .rst_n(rst_n), .guard_failed(guard_failed), .guard_kill(guard_kill),
        .begin_valid(begin_valid), .begin_record(begin_record),
        .candidate_begin_ready(candidate_begin_ready), .begin_ready(begin_ready),
        .certificate_valid(certificate_valid), .certificate_begin(certificate_begin),
        .certificate_facts(facts),
        .hub_ctl_valid(hub_ctl_valid), .hub_candidate_ctl_ready(hub_candidate_ctl_ready),
        .hub_ctl_op(hub_ctl_op), .hub_ctl_pool(hub_ctl_pool), .hub_ctl_kind(hub_ctl_kind),
        .hub_ctl_lease(hub_ctl_lease), .hub_ctl_job(hub_ctl_job),
        .hub_ctl_corr(hub_ctl_corr), .hub_ctl_expected_rsp(hub_ctl_expected_rsp),
        .hub_ctl_base_tag(hub_ctl_base_tag), .hub_ctl_dw_oh(hub_ctl_dw_oh),
        .hub_ctl_dw_ow(hub_ctl_dw_ow), .hub_ctl_dw_sh2(hub_ctl_dw_sh2),
        .hub_ctl_dw_sw2(hub_ctl_dw_sw2), .hub_ctl_dw_tail_valid(hub_ctl_dw_tail_valid),
        .hub_ctl_stem_gray(hub_ctl_stem_gray), .hub_ctl_ocr_edge8(hub_ctl_ocr_edge8),
        .hub_ctl_dense_packed_s1(hub_ctl_dense_packed_s1),
        .hub_candidate_ctl_rsp_valid(hub_candidate_ctl_rsp_valid),
        .hub_ctl_rsp_ready(hub_ctl_rsp_ready), .hub_ctl_rsp_type(hub_ctl_rsp_type),
        .hub_ctl_rsp_pool(hub_ctl_rsp_pool), .hub_ctl_rsp_kind(hub_ctl_rsp_kind),
        .hub_ctl_rsp_lease(hub_ctl_rsp_lease), .hub_ctl_rsp_job(hub_ctl_rsp_job),
        .hub_ctl_rsp_corr(hub_ctl_rsp_corr),
        .hub_dense_req_valid(hub_dense_req_valid),
        .hub_candidate_dense_req_ready(hub_candidate_dense_req_ready),
        .hub_dense_req_pool(hub_dense_req_pool), .hub_dense_req_lease(hub_dense_req_lease),
        .hub_dense_req_job(hub_dense_req_job), .hub_dense_req_depth_a(hub_dense_req_depth_a),
        .hub_dense_req_depth_b(hub_dense_req_depth_b),
        .hub_dense_req_row_a(hub_dense_req_row_a), .hub_dense_req_row_b(hub_dense_req_row_b),
        .hub_dense_req_selector(hub_dense_req_selector),
        .hub_dense_req_packed_s1(hub_dense_req_packed_s1),
        .hub_dense_req_tail_valid(hub_dense_req_tail_valid),
        .hub_dense_req_tag(hub_dense_req_tag),
        .hub_candidate_rsp_valid(hub_candidate_rsp_valid), .hub_rsp_ready(hub_rsp_ready),
        .hub_rsp_kind(hub_rsp_kind), .hub_rsp_pool(hub_rsp_pool),
        .hub_rsp_lease(hub_rsp_lease), .hub_rsp_job(hub_rsp_job),
        .hub_rsp_shared(hub_rsp_shared),
        .hub_rsp_dense_tail_valid(hub_rsp_dense_tail_valid), .hub_rsp_tag(hub_rsp_tag),
        .hub_packet_fault_now(hub_packet_fault_now),
        .hub_local_fault_sticky(hub_local_fault_sticky),
        .hub_observed_collision(hub_observed_collision),
        .mean_in_valid(mean_in_valid), .mean_candidate_in_ready(mean_candidate_in_ready),
        .mean_in_kind(mean_in_kind), .mean_in_first(mean_in_first),
        .mean_in_last(mean_in_last), .mean_in_sample_index(mean_in_sample_index),
        .mean_in_value(mean_in_value), .mean_in_lane_mask(mean_in_lane_mask),
        .mean_in_source_error(mean_in_source_error), .mean_in_tag(mean_in_tag),
        .mean_candidate_out_valid(mean_candidate_out_valid), .mean_out_ready(mean_out_ready),
        .mean_out_kind(mean_out_kind), .mean_out_value(mean_out_value),
        .mean_out_lane_mask(mean_out_lane_mask), .mean_out_error(mean_out_error),
        .mean_out_tag(mean_out_tag), .mean_out_count(mean_out_count),
        .mean_packet_fault_now(mean_packet_fault_now),
        .mean_local_fault_sticky(mean_local_fault_sticky),
        .candidate_store_valid(candidate_store_valid), .store_valid(store_valid),
        .store_ready(store_ready), .store_record(store_record),
        .store_packet_fault_now(store_packet_fault_now),
        .store_observed_collision(store_observed_collision),
        .candidate_publication_valid(candidate_publication_valid),
        .publication_valid(publication_valid), .publication_ready(publication_ready),
        .publication_record(publication_record),
        .publication_packet_fault_now(publication_packet_fault_now),
        .candidate_result_valid(candidate_result_valid), .result_valid(result_valid),
        .result_ready(result_ready), .result_record(result_record),
        .result_packet_fault_now(result_packet_fault_now),
        .parent_cause(parent_cause), .parent_observed_cause(parent_observed_cause),
        .fault(fault), .kill(kill), .diagnostic_valid(diagnostic_valid),
        .diagnostic_record(diagnostic_record)
    );

    task build_begin;
        begin
            identity = 1664'd0;
            identity[1343:1280] = 64'h0000_0000_0000_0001;   // epoch
            identity[1407:1344] = 64'h0000_0000_0000_0002;   // frame id
            identity[1471:1408] = job_id;                    // head job id
            identity[1535:1472] = 64'h0000_0000_0000_1234;   // invocation
            identity[1599:1536] = 64'h0000_0000_0000_0055;   // source lease
            identity[1663:1600] = 64'h0000_0000_0000_00aa;   // destination lease
            // BankBinding: pool, generation, bank_job, bind_corr, publication_ref
            source = {64'h44, 32'h33, job_id, 64'h11, 1'b0};
            destination = {64'h77, 32'h66, job_id, 64'h22, 1'b1};
            begin_record = {registry_ref, mean_base, dense_base, destination,
                            source, identity, transaction, 2'd0, 2'd0, 2'd0};
            certificate_begin = begin_record;
        end
    endtask

    // Protocol responder. One pulse per ready window; the DUT leaves the phase
    // on the accepting edge, so the responder never sends a duplicate reply.
    reg ctl_pending = 0;
    reg [1:0] ctl_type_q = 0;
    always @(posedge clk) begin
        if (!rst_n || !enable) begin
            hub_candidate_ctl_rsp_valid <= 0;
            hub_candidate_rsp_valid <= 0;
            ctl_pending <= 0;
        end else begin
            // control replies
            if (hub_ctl_rsp_ready && !ctl_pending && !hub_candidate_ctl_rsp_valid) begin
                hub_candidate_ctl_rsp_valid <= 1;
                ctl_pending <= 1;
                hub_ctl_rsp_pool <= source[0];
                hub_ctl_rsp_kind <= 2'd0;
                hub_ctl_rsp_lease <= source[64:1];
                hub_ctl_rsp_job <= source[128:65];
                hub_ctl_rsp_corr <= source[160:129];
                hub_ctl_rsp_type <= ctl_type_q;
            end else begin
                hub_candidate_ctl_rsp_valid <= 0;
                if (!hub_ctl_rsp_ready) ctl_pending <= 0;
                else ctl_pending <= 0;
            end
            // remember the request op for the reply phase
            if (hub_ctl_valid && hub_candidate_ctl_ready) begin
                case (hub_ctl_op)
                    2'd0: ctl_type_q <= 2'd0;
                    2'd1: ctl_type_q <= 2'd1;
                    default: ctl_type_q <= 2'd3;
                endcase
            end else if (!hub_ctl_valid && hub_ctl_rsp_ready && !ctl_pending) begin
                ctl_type_q <= 2'd2; // SOURCE_DONE release-ahead reply
            end
            // dense responses: one cycle after the request
            if (hub_dense_req_valid) begin
                hub_candidate_rsp_valid <= 1;
                hub_rsp_kind <= 2'd0;
                hub_rsp_pool <= source[0];
                hub_rsp_lease <= source[64:1];
                hub_rsp_job <= source[128:65];
                hub_rsp_tag <= hub_dense_req_tag;
                hub_rsp_shared <= 128'h0202_0202_0202_0202_0202_0202_0202_0202;
                hub_rsp_dense_tail_valid <= 16'hffff;
            end else begin
                hub_candidate_rsp_valid <= 0;
            end
        end
    end

    // counters and per-beat checks; this block is the only driver of
    // mean_candidate_out_valid, so the count and the pulse cannot race.
    always @(posedge clk) begin
      if (!rst_n || !enable) begin
        mean_candidate_out_valid <= 0;
      end else begin
        if (hub_dense_req_valid && hub_candidate_dense_req_ready) begin
            checks = checks + 1;
            if (hub_dense_req_tag !== dense_base + dense_req) begin
                errors = errors + 1;
                $display("TB_MEAN96_FE: MISMATCH dense tag %h exp %h",
                    hub_dense_req_tag, dense_base + dense_req);
            end
            if (hub_dense_req_pool !== source[0] ||
                hub_dense_req_lease !== source[64:1] ||
                hub_dense_req_job !== source[128:65]) begin
                errors = errors + 1;
                $display("TB_MEAN96_FE: MISMATCH dense source binding");
            end
            dense_req = dense_req + 1;
        end
        if (hub_ctl_valid && hub_candidate_ctl_ready) ctl_req = ctl_req + 1;
        if (hub_candidate_ctl_rsp_valid && hub_ctl_rsp_ready) ctl_rsp = ctl_rsp + 1;
        if (hub_candidate_rsp_valid && hub_rsp_ready) begin
            checks = checks + 1;
            if (hub_rsp_tag !== dense_base + dense_rsp) begin
                errors = errors + 1;
                $display("TB_MEAN96_FE: MISMATCH response order tag %h exp %h",
                    hub_rsp_tag, dense_base + dense_rsp);
            end
            dense_rsp = dense_rsp + 1;
        end
        if (mean_in_valid && mean_candidate_in_ready) begin
            checks = checks + 1;
            if (mean_in_tag !== mean_base + (mean_in / 36)) begin
                errors = errors + 1;
                $display("TB_MEAN96_FE: MISMATCH mean tag %h exp %h",
                    mean_in_tag, mean_base + (mean_in / 36));
            end
            if (mean_in_kind !== 2'd0 || mean_in_lane_mask !== 12'hfff ||
                mean_in_source_error !== 12'd0 ||
                mean_in_first !== ((mean_in % 36 == 0) ? 1'b1 : 1'b0) ||
                mean_in_last !== ((mean_in % 36 == 35) ? 1'b1 : 1'b0)) begin
                errors = errors + 1;
                $display("TB_MEAN96_FE: MISMATCH mean input fields idx=%0d", mean_in);
            end
            mean_in = mean_in + 1;
            if (mean_in % 36 == 0) begin
                mean_candidate_out_valid <= 1;
                mean_out_tag <= mean_base + (mean_in / 36 - 1);
            end else begin
                mean_candidate_out_valid <= 0;
            end
        end else begin
            mean_candidate_out_valid <= 0;
        end
        if (mean_candidate_out_valid && mean_out_ready) mean_out = mean_out + 1;
        if (store_valid && store_ready) begin
            checks = checks + 1;
            if (store_record[1891:1889] !== stores / 12 ||
                store_record[1895:1892] !== stores % 12) begin
                errors = errors + 1;
                $display("TB_MEAN96_FE: MISMATCH store order s=%0d g=%0d l=%0d",
                    stores, store_record[1891:1889], store_record[1895:1892]);
            end
            if (store_record[1929:1928] !== 2'b11 ||
                store_record[1927:1920] !== 8'd0) begin
                errors = errors + 1;
                $display("TB_MEAN96_FE: MISMATCH store byte enable/word");
            end
            stores = stores + 1;
        end
        if (publication_valid && publication_ready) begin
            pubs = pubs + 1;
            checks = checks + 1;
            if (publication_record[1984:1889] !== {96{1'b1}}) begin
                errors = errors + 1;
                $display("TB_MEAN96_FE: MISMATCH publication written mask");
            end
        end
        if (result_valid && result_ready) begin
            results = results + 1;
            checks = checks + 1;
            if (result_record[2158:2150] !== 9'd432 ||
                result_record[2167:2159] !== 9'd432 ||
                result_record[2176:2168] !== 9'd288 ||
                result_record[2180:2177] !== 4'd8 ||
                result_record[2187:2181] !== 7'd96 ||
                result_record[2283:2188] !== {96{1'b1}} ||
                result_record[2284] !== 1'b1 || result_record[2285] !== 1'b1) begin
                errors = errors + 1;
                $display("TB_MEAN96_FE: MISMATCH result counts %h", result_record);
            end
            if (result_record[35:4] !== transaction ||
                result_record[1699:36] !== identity ||
                result_record[1924:1700] !== source ||
                result_record[2149:1925] !== destination) begin
                errors = errors + 1;
                $display("TB_MEAN96_FE: MISMATCH result identity/bindings");
            end
        end
      end
    end

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; enable = 0; begin_valid = 0;
            guard_failed = 0; guard_kill = 0; facts = 16'h6fff;
            hub_candidate_ctl_rsp_valid = 0; hub_candidate_rsp_valid = 0;
            dense_req = 0; dense_rsp = 0; ctl_req = 0; ctl_rsp = 0;
            mean_in = 0; mean_out = 0; stores = 0; pubs = 0; results = 0;
            repeat (3) @(posedge clk);
            @(negedge clk); rst_n = 1;
            repeat (3) @(posedge clk);
        end
    endtask

    initial begin
        build_begin();
        reset_dut();
        // F/K gating before the session: candidate capacity stays, public not
        checks = checks + 1;
        if (candidate_begin_ready !== 1'b1) begin errors = errors + 1;
            $display("TB_MEAN96_FE: MISMATCH candidate_begin_ready after reset"); end
        guard_failed = 1; #1;
        checks = checks + 1;
        if (begin_ready !== 1'b0) begin
            errors = errors + 1;
            $display("TB_MEAN96_FE: MISMATCH F gating begin_ready=%b",
                begin_ready);
        end
        guard_failed = 0; #1;

        // full legal session
        enable = 1;
        @(negedge clk); begin_valid = 1;
        @(posedge clk);
        checks = checks + 1;
        if (!(begin_ready === 1'b1)) begin errors = errors + 1;
            $display("TB_MEAN96_FE: MISMATCH begin not accepted"); end
        @(negedge clk); begin_valid = 0;

        // watchdog on the session
        i = 0;
        while (results == 0 && i < 60000) begin
            @(posedge clk);
            if (publication_valid && publication_ready)
                facts <= expected_facts_after_pub;
            i = i + 1;
        end
        checks = checks + 1;
        if (results != 1) begin errors = errors + 1;
            $display("TB_MEAN96_FE: MISMATCH session did not finish (i=%0d)", i); end
        repeat (5) @(posedge clk);
        checks = checks + 1;
        if (fault !== 1'b0 || diagnostic_valid !== 1'b0) begin errors = errors + 1;
            $display("TB_MEAN96_FE: MISMATCH unexpected fault code %0d", diagnostic_record[7:0]); end
        checks = checks + 1;
        if (dense_req != 432 || dense_rsp != 432 || mean_in != 288 ||
            mean_out != 8 || stores != 96 || pubs != 1 || results != 1 ||
            ctl_req != 3 || ctl_rsp != 4) begin
            errors = errors + 1;
            $display("TB_MEAN96_FE: MISMATCH counts req=%0d rsp=%0d min=%0d mout=%0d st=%0d pub=%0d res=%0d creq=%0d crsp=%0d",
                dense_req, dense_rsp, mean_in, mean_out, stores, pubs, results, ctl_req, ctl_rsp);
        end

        // malformed begin: kind != 0 -> code 1
        reset_dut(); enable = 1;
        begin_record[1:0] = 2'd1;
        @(negedge clk); begin_valid = 1;
        @(posedge clk); @(negedge clk); begin_valid = 0;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (diagnostic_record[7:0] !== 8'd1) begin errors = errors + 1;
            $display("TB_MEAN96_FE: MISMATCH bad begin code %0d", diagnostic_record[7:0]); end
        build_begin();

        // certificate begin mismatch -> code 2
        reset_dut(); enable = 1; certificate_begin = begin_record ^ 2280'd1;
        @(negedge clk); begin_valid = 1;
        @(posedge clk); @(negedge clk); begin_valid = 0;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (diagnostic_record[7:0] !== 8'd2) begin errors = errors + 1;
            $display("TB_MEAN96_FE: MISMATCH certificate begin code %0d", diagnostic_record[7:0]); end
        certificate_begin = begin_record;

        // certificate facts mismatch -> code 4
        reset_dut(); enable = 1; facts = 16'h6fbf;
        @(negedge clk); begin_valid = 1;
        @(posedge clk); @(negedge clk); begin_valid = 0;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (diagnostic_record[7:0] !== 8'd4) begin errors = errors + 1;
            $display("TB_MEAN96_FE: MISMATCH certificate facts code %0d", diagnostic_record[7:0]); end
        facts = 16'h6fff;

        if (errors == 0) $display("TB_MEAN96_FE: PASS checks=%0d errors=0", checks);
        else $display("TB_MEAN96_FE: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #40000000; $display("TB_MEAN96_FE: FAIL watchdog"); $fatal(1); end
endmodule
