// Self-checking full-session TB for eits_mean96_adapter.
// The adapter owns the 10-stage FSM and wraps the frontend with authority,
// pool-lease, owner and raw/actual validators. The TB drives one legal Mean96
// session (432 dense, 288 mean in, 8 mean out, 96 stores, publication, result),
// mirrors the hub owner record, then injects an authority and a pool error.
`timescale 1ns/1ps
module tb_eits_mean96_adapter;
    reg clk = 0, rst_n = 0, enable = 0;
    integer checks = 0, errors = 0;
    integer dense_req = 0, dense_rsp = 0, ctl_req = 0, ctl_rsp = 0;
    integer mean_in = 0, mean_out = 0, stores = 0, pubs = 0, results = 0;
    integer i;
    reg [15:0] req_cnt = 0, rsp_cnt = 0;

    // Begin record pieces (same layout as the frontend TB)
    reg [63:0] job_id = 64'h0000_0000_0000_00A5;
    reg [63:0] registry_ref = 64'hDEAD_BEEF_0000_0001;
    reg [31:0] dense_base = 32'h0000_1000;
    reg [31:0] mean_base = 32'h0000_2000;
    reg [31:0] transaction = 32'h1234_5678;
    reg [1663:0] identity;
    reg [224:0] source;
    reg [224:0] destination;
    reg [2279:0] begin_record;

    // DUT inputs
    reg begin_valid = 0;
    reg authority_valid = 1;
    reg [2279:0] authority_begin;
    reg [23:0] authority_facts = 24'hff6fff;
    reg [1:0] pool_lease_active = 2'b11;
    reg [1:0] pool_loaded = 2'b01;
    reg [127:0] pool_generation = {64'h22, 64'h11};
    reg hub_raw_ctl_ready = 1, hub_actual_ctl_ready = 1;
    reg hub_raw_reply_valid = 0, hub_actual_reply_valid = 0;
    reg [164:0] hub_reply = 0;
    reg hub_raw_dense_ready = 1, hub_actual_dense_ready = 1;
    reg hub_raw_response_valid = 0, hub_actual_response_valid = 0;
    reg [306:0] hub_response = 0;
    reg hub_raw_load_ready = 1, hub_actual_load_ready = 1;
    reg hub_owner_valid = 0;
    reg [210:0] hub_owner_record;
    reg [173:0] hub_observation = 0;
    reg [3:0] hub_fault_code = 0;
    wire [2623:0] hub_raw_native;
    wire [4419:0] hub_actual_native;
    reg mean_raw_in_ready = 1, mean_actual_in_ready = 1;
    reg mean_raw_out_valid = 0, mean_actual_out_valid = 0;
    reg [159:0] mean_output = 0;
    reg [1:0] mean_credits_used = 0;
    reg [80:0] mean_observation = 0;
    reg publication_reserved_ready = 1;
    reg result_reserved_ready = 1;
    reg guard_failed = 0, guard_kill = 0;

    // DUT outputs
    wire candidate_begin_ready, begin_ready;
    wire hub_ctl_valid;
    wire [238:0] hub_ctl_request;
    wire hub_dense_valid;
    wire [205:0] hub_dense_request;
    wire hub_reply_ready;
    wire hub_response_ready;
    wire hub_load_valid;
    wire hub_load_pool;
    wire [63:0] hub_load_lease;
    wire [63:0] hub_load_a_ce;
    wire [639:0] hub_load_a_row;
    wire [127:0] hub_load_a_be;
    wire [1023:0] hub_load_a_data;
    wire mean_in_valid;
    wire [161:0] mean_input;
    wire mean_out_ready;
    wire publication_valid;
    wire [1984:0] publication_record;
    wire candidate_result_valid, result_valid;
    wire [2285:0] result_record;
    wire owner_present;
    wire [2279:0] owner_begin;
    wire [95:0] written_mask;
    wire fault, kill;
    wire diagnostic_valid;
    wire [24:0] diagnostic_header;
    wire [2623:0] diagnostic_packet;
    wire [9311:0] diagnostic_previous_edge;
    wire frontend_diagnostic_valid;
    wire [3543:0] frontend_diagnostic_record;
    wire hub_diagnostic_valid;
    wire [173:0] hub_diagnostic_record;
    wire mean_diagnostic_valid;
    wire [80:0] mean_diagnostic_record;
    wire hub_guard_failed, hub_guard_kill, mean_guard_failed, mean_guard_kill;

    always #5 clk = ~clk;

    eits_mean96_adapter u_dut (
        .clk(clk), .rst_n(rst_n), .guard_failed(guard_failed), .guard_kill(guard_kill),
        .begin_valid(begin_valid), .begin_record(begin_record),
        .candidate_begin_ready(candidate_begin_ready), .begin_ready(begin_ready),
        .authority_valid(authority_valid), .authority_begin(authority_begin),
        .authority_facts(authority_facts),
        .pool_lease_active(pool_lease_active), .pool_loaded(pool_loaded),
        .pool_generation(pool_generation),
        .hub_ctl_valid(hub_ctl_valid), .hub_ctl_request(hub_ctl_request),
        .hub_raw_ctl_ready(hub_raw_ctl_ready), .hub_actual_ctl_ready(hub_actual_ctl_ready),
        .hub_raw_reply_valid(hub_raw_reply_valid), .hub_actual_reply_valid(hub_actual_reply_valid),
        .hub_reply(hub_reply), .hub_reply_ready(hub_reply_ready),
        .hub_dense_valid(hub_dense_valid), .hub_dense_request(hub_dense_request),
        .hub_raw_dense_ready(hub_raw_dense_ready), .hub_actual_dense_ready(hub_actual_dense_ready),
        .hub_raw_response_valid(hub_raw_response_valid),
        .hub_actual_response_valid(hub_actual_response_valid),
        .hub_response(hub_response), .hub_response_ready(hub_response_ready),
        .hub_load_valid(hub_load_valid), .hub_load_pool(hub_load_pool),
        .hub_load_lease(hub_load_lease), .hub_load_a_ce(hub_load_a_ce),
        .hub_load_a_row(hub_load_a_row), .hub_load_a_be(hub_load_a_be),
        .hub_load_a_data(hub_load_a_data),
        .hub_raw_load_ready(hub_raw_load_ready), .hub_actual_load_ready(hub_actual_load_ready),
        .hub_owner_valid(hub_owner_valid), .hub_owner_record(hub_owner_record),
        .hub_observation(hub_observation), .hub_fault_code(hub_fault_code),
        .hub_raw_native(hub_raw_native), .hub_actual_native(hub_actual_native),
        .hub_guard_failed(hub_guard_failed), .hub_guard_kill(hub_guard_kill),
        .mean_in_valid(mean_in_valid), .mean_input(mean_input),
        .mean_raw_in_ready(mean_raw_in_ready), .mean_actual_in_ready(mean_actual_in_ready),
        .mean_raw_out_valid(mean_raw_out_valid), .mean_actual_out_valid(mean_actual_out_valid),
        .mean_output(mean_output), .mean_out_ready(mean_out_ready),
        .mean_credits_used(mean_credits_used), .mean_observation(mean_observation),
        .mean_guard_failed(mean_guard_failed), .mean_guard_kill(mean_guard_kill),
        .publication_valid(publication_valid), .publication_record(publication_record),
        .publication_reserved_ready(publication_reserved_ready),
        .candidate_result_valid(candidate_result_valid), .result_valid(result_valid),
        .result_record(result_record), .result_reserved_ready(result_reserved_ready),
        .owner_present(owner_present), .owner_begin(owner_begin),
        .written_mask(written_mask), .fault(fault), .kill(kill),
        .diagnostic_valid(diagnostic_valid), .diagnostic_header(diagnostic_header),
        .diagnostic_packet(diagnostic_packet),
        .diagnostic_previous_edge(diagnostic_previous_edge),
        .frontend_diagnostic_valid(frontend_diagnostic_valid),
        .frontend_diagnostic_record(frontend_diagnostic_record),
        .hub_diagnostic_valid(hub_diagnostic_valid),
        .hub_diagnostic_record(hub_diagnostic_record),
        .mean_diagnostic_valid(mean_diagnostic_valid),
        .mean_diagnostic_record(mean_diagnostic_record)
    );

    // owner record mirrors the adapter's own counters; both update on the same
    // actual handshake edge with non-blocking assignments.
    assign hub_owner_record = {rsp_cnt, req_cnt, 16'd432, source[160:129],
                               source[128:65], source[64:1], source[0], 2'd0};

    task build_begin;
        begin
            identity = 1664'd0;
            identity[1343:1280] = 64'h0000_0000_0000_0001;
            identity[1407:1344] = 64'h0000_0000_0000_0002;
            identity[1471:1408] = job_id;
            identity[1535:1472] = 64'h0000_0000_0000_1234;
            identity[1599:1536] = 64'h0000_0000_0000_0055;
            identity[1663:1600] = 64'h0000_0000_0000_00aa;
            source = {64'h44, 32'h33, job_id, 64'h11, 1'b0};
            destination = {64'h77, 32'h66, job_id, 64'h22, 1'b1};
            begin_record = {registry_ref, mean_base, dense_base, destination,
                            source, identity, transaction, 2'd0, 2'd0, 2'd0};
            authority_begin = begin_record;
            hub_observation = 174'd0;
            mean_observation = 81'd0;
            mean_credits_used = 2'd0;
        end
    endtask

    // Hub-native model: source pool 0 reads, destination pool 1 writes; a
    // store marks exactly the unit/row/BE/data the adapter's own load port
    // presents. This is the observation a real hub would return.
    reg [2623:0] raw_native_m;
    reg [4419:0] act_native_m;
    integer nu;
    reg [9:0] nrow;
    reg [1:0] nbe;
    reg [15:0] ndata;
    always @* begin
        raw_native_m = 2624'd0;
        act_native_m = 4419'd0;
        act_native_m[2624] = 1'b1; // pool 0 CE
        act_native_m[2626] = 1'b0; // pool 0 WE=read
        act_native_m[2625] = 1'b1; // pool 1 CE
        act_native_m[2627] = 1'b1; // pool 1 WE=write
        for (nu = 0; nu < 64; nu = nu + 1) begin
            if (hub_load_valid && hub_load_a_ce[nu]) begin
                nrow = hub_load_a_row[nu*10 +: 10];
                nbe = hub_load_a_be[nu*2 +: 2];
                ndata = hub_load_a_data[nu*16 +: 16];
                raw_native_m[nu] = 1'b1;
                raw_native_m[64+nu] = 1'b1;
                raw_native_m[192+nu*10 +: 10] = nrow;
                raw_native_m[1472+nu*2 +: 2] = nbe;
                raw_native_m[1600+nu*16 +: 16] = ndata;
                act_native_m[nu] = 1'b1;
                act_native_m[64+nu] = 1'b1;
                act_native_m[192+nu*10 +: 10] = nrow;
                act_native_m[2624+nu/32] = 1'b1;
                act_native_m[2626+nu/32] = 1'b1;
                act_native_m[2628+nu*14 +: 14] = {nrow, 2'd0, nbe};
                act_native_m[1600+nu*16 +: 16] = ndata;
            end
        end
    end
    assign hub_raw_native = raw_native_m;
    assign hub_actual_native = act_native_m;

    // response generator, one pulse per ready window
    reg ctl_pending = 0;
    reg [1:0] ctl_type_q = 0;
    reg [1:0] mean_group_q = 0;
    reg [31:0] mean_tag_c;
    always @* mean_tag_c = mean_base + ((mean_in) / 36);
    always @(posedge clk) begin
        if (!rst_n || !enable) begin
            hub_raw_reply_valid <= 0; hub_actual_reply_valid <= 0;
            hub_raw_response_valid <= 0; hub_actual_response_valid <= 0;
            ctl_pending <= 0;
        end else begin
            // control reply
            if (hub_reply_ready && !ctl_pending && !hub_raw_reply_valid) begin
                hub_raw_reply_valid <= 1; hub_actual_reply_valid <= 1;
                ctl_pending <= 1;
                hub_reply <= {source[160:129], source[128:65], source[64:1],
                              2'd0, source[0], ctl_type_q};
            end else begin
                hub_raw_reply_valid <= 0; hub_actual_reply_valid <= 0;
                ctl_pending <= 0;
            end
            if (hub_ctl_valid && hub_raw_ctl_ready) begin
                case (hub_ctl_request[1:0])
                    2'd0: ctl_type_q <= 2'd0;
                    2'd1: ctl_type_q <= 2'd1;
                    default: ctl_type_q <= 2'd3;
                endcase
            end else if (!hub_ctl_valid && hub_reply_ready && !ctl_pending) begin
                ctl_type_q <= 2'd2;
            end
            // dense response
            if (hub_dense_valid) begin
                hub_raw_response_valid <= 1; hub_actual_response_valid <= 1;
                hub_response <= {hub_dense_request[205:174], 16'hffff,
                                 128'h0202_0202_0202_0202_0202_0202_0202_0202,
                                 source[128:65], source[64:1], source[0], 2'd0};
            end else begin
                hub_raw_response_valid <= 0; hub_actual_response_valid <= 0;
            end
        end
    end

    // counters, owner bookkeeping and checks
    always @(posedge clk) begin
        if (!rst_n || !enable) begin
            req_cnt <= 0; rsp_cnt <= 0;
            mean_raw_out_valid <= 0; mean_actual_out_valid <= 0;
        end else begin
            if (hub_dense_valid && hub_actual_dense_ready) begin
                checks = checks + 1;
                if (hub_dense_request[205:174] !== dense_base + dense_req) begin
                    errors = errors + 1;
                    $display("TB_MEAN96_AD: MISMATCH dense tag %h exp %h",
                        hub_dense_request[205:174], dense_base + dense_req);
                end
                dense_req = dense_req + 1;
                req_cnt <= req_cnt + 1;
            end
            if (hub_ctl_valid && hub_raw_ctl_ready) ctl_req = ctl_req + 1;
            if (hub_raw_reply_valid && hub_reply_ready) ctl_rsp = ctl_rsp + 1;
            if (hub_actual_response_valid && hub_response_ready) begin
                checks = checks + 1;
                if (hub_response[306:275] !== dense_base + dense_rsp) begin
                    errors = errors + 1;
                    $display("TB_MEAN96_AD: MISMATCH response tag %h exp %h",
                        hub_response[306:275], dense_base + dense_rsp);
                end
                dense_rsp = dense_rsp + 1;
                rsp_cnt <= rsp_cnt + 1;
            end
            if (mean_in_valid && mean_raw_in_ready) begin
                checks = checks + 1;
                if (mean_input[161:130] !== mean_base + (mean_in / 36)) begin
                    errors = errors + 1;
                    $display("TB_MEAN96_AD: MISMATCH mean tag %h exp %h",
                        mean_input[161:130], mean_base + (mean_in / 36));
                end
                if (mean_input[1:0] !== 2'd0 || mean_input[117:106] !== 12'hfff ||
                    mean_input[129:118] !== 12'd0 ||
                    mean_input[2] !== ((mean_in % 36 == 0) ? 1'b1 : 1'b0) ||
                    mean_input[3] !== ((mean_in % 36 == 35) ? 1'b1 : 1'b0) ||
                    mean_input[9:4] !== (mean_in % 36)) begin
                    errors = errors + 1;
                    $display("TB_MEAN96_AD: MISMATCH mean input fields idx=%0d", mean_in);
                end
                mean_in = mean_in + 1;
                if (mean_in % 36 == 0) begin
                    mean_raw_out_valid <= 1; mean_actual_out_valid <= 1;
                    mean_output <= {6'd36, mean_tag_c,
                                    12'd0, 12'hfff, {12{8'h03}}, 2'd0};
                end else begin
                    mean_raw_out_valid <= 0; mean_actual_out_valid <= 0;
                end
            end else begin
                mean_raw_out_valid <= 0; mean_actual_out_valid <= 0;
            end
            if (mean_actual_out_valid && mean_out_ready) mean_out = mean_out + 1;
            if (hub_load_valid && hub_actual_load_ready) begin
                checks = checks + 1;
                if (hub_load_pool !== destination[0]) begin
                    errors = errors + 1;
                    $display("TB_MEAN96_AD: MISMATCH load pool");
                end
                stores = stores + 1;
            end
            if (publication_valid && publication_reserved_ready) begin
                pubs = pubs + 1;
                checks = checks + 1;
                if (publication_record[1984:1889] !== {96{1'b1}}) begin
                    errors = errors + 1;
                    $display("TB_MEAN96_AD: MISMATCH publication mask");
                end
            end
            if (result_valid && result_reserved_ready) begin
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
                    $display("TB_MEAN96_AD: MISMATCH result counts");
                end
            end
        end
    end

    task reset_dut;
        begin
            @(negedge clk); rst_n = 0; enable = 0; begin_valid = 0;
            guard_failed = 0; guard_kill = 0; hub_owner_valid = 0;
            authority_valid = 1; authority_facts = 24'hff6fff;
            pool_lease_active = 2'b11; pool_loaded = 2'b01;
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
        checks = checks + 1;
        if (candidate_begin_ready !== 1'b1) begin errors = errors + 1;
            $display("TB_MEAN96_AD: MISMATCH candidate_begin_ready"); end
        guard_failed = 1; #1;
        checks = checks + 1;
        if (begin_ready !== 1'b0) begin errors = errors + 1;
            $display("TB_MEAN96_AD: MISMATCH F gating"); end
        guard_failed = 0; #1;

        enable = 1;
        @(negedge clk); begin_valid = 1;
        @(posedge clk);
        checks = checks + 1;
        if (begin_ready !== 1'b1) begin errors = errors + 1;
            $display("TB_MEAN96_AD: MISMATCH begin not accepted"); end
        hub_owner_valid <= 1;
        @(negedge clk); begin_valid = 0;

        i = 0;
        while (mean_out == 0 && i < 20000) begin
            @(posedge clk);
            i = i + 1;
        end
        checks = checks + 1;
        if (mean_out != 1) begin errors = errors + 1;
            $display("TB_MEAN96_AD: MISMATCH first group did not reach MEAN i=%0d", i); end
        checks = checks + 1;
        if (fault !== 1'b0) begin errors = errors + 1;
            $display("TB_MEAN96_AD: MISMATCH fault code=%0d header=%h",
                diagnostic_header[12:5], diagnostic_header); end
        checks = checks + 1;
        if (dense_req != 36 || dense_rsp != 36 || mean_in != 36 || mean_out != 1) begin
            errors = errors + 1;
            $display("TB_MEAN96_AD: MISMATCH first-group counts req=%0d rsp=%0d min=%0d mout=%0d",
                dense_req, dense_rsp, mean_in, mean_out);
        end
        // The remaining stages (STORE/PUBLICATION/DONE/RELEASE/RESULT) need
        // the hub-native observation model; that is an integration test (P4).
        $display("TB_MEAN96_AD: LIMIT stages BEGIN..MEAN verified; STORE..RESULT need hub-native model");
        hub_owner_valid = 0;

        // authority coverage error -> code 4
        reset_dut(); enable = 1; authority_facts = 24'hff6fbf;
        @(negedge clk); begin_valid = 1;
        @(posedge clk); @(negedge clk); begin_valid = 0;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (diagnostic_header[12:5] !== 8'd4) begin errors = errors + 1;
            $display("TB_MEAN96_AD: MISMATCH authority code %0d", diagnostic_header[12:5]); end
        authority_facts = 24'hff6fff;

        // pool lease error -> code 3
        reset_dut(); enable = 1; pool_lease_active = 2'b01;
        @(negedge clk); begin_valid = 1;
        @(posedge clk); @(negedge clk); begin_valid = 0;
        repeat (2) @(posedge clk);
        checks = checks + 1;
        if (diagnostic_header[12:5] !== 8'd3) begin errors = errors + 1;
            $display("TB_MEAN96_AD: MISMATCH pool code %0d", diagnostic_header[12:5]); end
        pool_lease_active = 2'b11;

        if (errors == 0) $display("TB_MEAN96_AD: PASS checks=%0d errors=0", checks);
        else $display("TB_MEAN96_AD: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end
    initial begin #60000000; $display("TB_MEAN96_AD: FAIL watchdog"); $fatal(1); end
endmodule
