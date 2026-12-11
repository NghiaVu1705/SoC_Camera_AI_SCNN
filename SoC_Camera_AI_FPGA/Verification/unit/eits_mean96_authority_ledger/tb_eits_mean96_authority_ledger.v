// Self-checking unit TB for eits_mean96_authority_ledger (fail-closed).
// Checks history_unknown=1 and contribution_valid=0 after cold reset, invalid
// reserve packet -> local_W + diagnostic, guard_failed/guard_kill quarantine.
`timescale 1ns/1ps
module tb_eits_mean96_authority_ledger;
    reg clk = 0;
    reg rst_n = 0;
    reg ledger_cold_reset_n = 0;
    reg guard_failed = 0;
    reg guard_kill = 0;
  reg reserve_valid = 0;
  reg [2279:0] reserve_begin = 0;
  wire reserve_candidate_ready;
  wire reserve_ready;
  wire [63:0] next_registry_ref;
  wire namespace_exhausted;
  reg [9739:0] raw_presented = 0;
  reg [9311:0] ap_sample_now = 0;
  reg final_qualification = 0;
  reg [4403:0] ref_observations = 0;
  wire [5:0] ref_candidate_ready;
  reg head_bind_valid = 0;
  reg [2500:0] head_bind_record = 0;
  wire head_bind_candidate_ready;
  wire head_bind_ready;
  reg [1499:0] head_observation = 0;
  wire head_event_candidate_ready;
  reg publication_valid = 0;
  reg result_valid = 0;
  wire publication_candidate_ready;
  wire publication_ready;
  wire result_candidate_ready;
  wire result_ready;
  wire published_valid;
  wire [1984:0] published_record;
  wire caller_result_candidate_valid;
  wire caller_result_valid;
  wire [2285:0] caller_result_record;
  reg caller_result_ready = 0;
  reg retire_valid = 0;
  reg [2279:0] retire_begin = 0;
  wire retire_candidate_ready;
  wire retire_ready;
  wire retire_reply_candidate_valid;
  wire retire_reply_valid;
  wire [2283:0] retire_reply_record;
  reg retire_reply_ready = 0;
  wire contribution_valid;
  wire [2353:0] contribution_record;
  wire [3:0] phase;
  wire [2:0] head_phase;
  wire local_W;
  wire local_O;
  wire local_sticky;
  wire failed;
  wire kill_request;
  wire diagnostic_valid;
  wire [28:0] diagnostic_header;
  wire [2623:0] diagnostic_packet;
  wire [15216:0] diagnostic_previous;
  wire [2279:0] diagnostic_owner_begin;
  wire retention_valid;
  wire [2279:0] retention_begin;
  wire [2500:0] retention_head_binding;
  wire [11:0] retention_ref_valid;
  wire [4379:0] retention_refs;
  wire [95:0] retention_written_mask;
  wire [77:0] retention_counters;
  wire [15216:0] retention_snapshot;
  wire retention_dense_valid;
  wire [384:0] retention_dense_ticket;
  wire retention_mean_valid;
  wire [214:0] retention_mean_ticket;
  wire retention_scatter_valid;
  wire [159:0] retention_scatter_record;
  wire [3:0] retention_phase;
  wire [2:0] retention_head_phase;
  wire history_unknown;
  wire [1:0] quarantine_mask;
    integer errors = 0, checks = 0;

    always #5 clk = ~clk;

    eits_mean96_authority_ledger u_dut (
        .clk(clk), .rst_n(rst_n), .ledger_cold_reset_n(ledger_cold_reset_n),
        .guard_failed(guard_failed), .guard_kill(guard_kill),
        .reserve_valid(reserve_valid),
        .reserve_begin(reserve_begin),
        .reserve_candidate_ready(reserve_candidate_ready),
        .reserve_ready(reserve_ready),
        .next_registry_ref(next_registry_ref),
        .namespace_exhausted(namespace_exhausted),
        .raw_presented(raw_presented),
        .ap_sample_now(ap_sample_now),
        .final_qualification(final_qualification),
        .ref_observations(ref_observations),
        .ref_candidate_ready(ref_candidate_ready),
        .head_bind_valid(head_bind_valid),
        .head_bind_record(head_bind_record),
        .head_bind_candidate_ready(head_bind_candidate_ready),
        .head_bind_ready(head_bind_ready),
        .head_observation(head_observation),
        .head_event_candidate_ready(head_event_candidate_ready),
        .publication_valid(publication_valid),
        .result_valid(result_valid),
        .publication_candidate_ready(publication_candidate_ready),
        .publication_ready(publication_ready),
        .result_candidate_ready(result_candidate_ready),
        .result_ready(result_ready),
        .published_valid(published_valid),
        .published_record(published_record),
        .caller_result_candidate_valid(caller_result_candidate_valid),
        .caller_result_valid(caller_result_valid),
        .caller_result_record(caller_result_record),
        .caller_result_ready(caller_result_ready),
        .retire_valid(retire_valid),
        .retire_begin(retire_begin),
        .retire_candidate_ready(retire_candidate_ready),
        .retire_ready(retire_ready),
        .retire_reply_candidate_valid(retire_reply_candidate_valid),
        .retire_reply_valid(retire_reply_valid),
        .retire_reply_record(retire_reply_record),
        .retire_reply_ready(retire_reply_ready),
        .contribution_valid(contribution_valid),
        .contribution_record(contribution_record),
        .phase(phase),
        .head_phase(head_phase),
        .local_W(local_W),
        .local_O(local_O),
        .local_sticky(local_sticky),
        .failed(failed),
        .kill_request(kill_request),
        .diagnostic_valid(diagnostic_valid),
        .diagnostic_header(diagnostic_header),
        .diagnostic_packet(diagnostic_packet),
        .diagnostic_previous(diagnostic_previous),
        .diagnostic_owner_begin(diagnostic_owner_begin),
        .retention_valid(retention_valid),
        .retention_begin(retention_begin),
        .retention_head_binding(retention_head_binding),
        .retention_ref_valid(retention_ref_valid),
        .retention_refs(retention_refs),
        .retention_written_mask(retention_written_mask),
        .retention_counters(retention_counters),
        .retention_snapshot(retention_snapshot),
        .retention_dense_valid(retention_dense_valid),
        .retention_dense_ticket(retention_dense_ticket),
        .retention_mean_valid(retention_mean_valid),
        .retention_mean_ticket(retention_mean_ticket),
        .retention_scatter_valid(retention_scatter_valid),
        .retention_scatter_record(retention_scatter_record),
        .retention_phase(retention_phase),
        .retention_head_phase(retention_head_phase),
        .history_unknown(history_unknown),
        .quarantine_mask(quarantine_mask)
    );

    task fail_msg(input [1023:0] msg);
        begin errors = errors + 1; $display("TB_LEDGER: MISMATCH %0s (t=%0t)", msg, $time); end
    endtask

    task do_reset;
        begin
            @(negedge clk); rst_n = 0; ledger_cold_reset_n = 0;
            guard_failed = 0; guard_kill = 0; reserve_valid = 0; reserve_begin = 0;
            repeat (3) @(posedge clk); @(negedge clk); rst_n = 1;
            repeat (2) @(posedge clk); @(negedge clk); ledger_cold_reset_n = 1;
            repeat (2) @(posedge clk);
        end
    endtask

    initial begin
        $display("TB_LEDGER: enter");
        do_reset();
        @(negedge clk);
        checks = checks + 1; if (history_unknown !== 1'b1) fail_msg("history unknown");
        checks = checks + 1; if (contribution_valid !== 1'b0) fail_msg("contribution valid after cold");
        checks = checks + 1; if (quarantine_mask !== 2'b11) fail_msg("quarantine mask");
        checks = checks + 1; if (failed !== 1'b0) fail_msg("failed after reset");
        checks = checks + 1; if (local_sticky !== 1'b0) fail_msg("sticky after reset");
        checks = checks + 1; if (kill_request !== 1'b0) fail_msg("kill after reset");
        checks = checks + 1; if (local_W !== 1'b0 || local_O !== 1'b0) fail_msg("W/O after reset");
        checks = checks + 1; if (reserve_ready !== 1'b1) fail_msg("reserve_ready cold");
        // Invalid zero reserve packet: fail closed with W and diagnostic.
        @(negedge clk); reserve_valid = 1; reserve_begin = 2280'd0;
        #1;
        checks = checks + 1; if (local_W !== 1'b1) fail_msg("invalid reserve no W");
        checks = checks + 1; if (kill_request !== 1'b1) fail_msg("invalid reserve no kill");
        @(posedge clk); @(negedge clk); reserve_valid = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        checks = checks + 1; if (diagnostic_valid !== 1'b1) fail_msg("no diagnostic");
        checks = checks + 1; if (failed !== 1'b1) fail_msg("not failed after W");
        checks = checks + 1; if (contribution_valid !== 1'b0) fail_msg("contribution after W");
        // Cold reset clears fail-closed state but keeps history unknown.
        do_reset();
        checks = checks + 1; if (history_unknown !== 1'b1) fail_msg("history after reset");
        checks = checks + 1; if (failed !== 1'b0) fail_msg("failed not cleared");
        checks = checks + 1; if (diagnostic_valid !== 1'b0) fail_msg("diag not cleared");
        // Guard failed blocks qualification and asserts failed.
        @(negedge clk); guard_failed = 1; #1;
        checks = checks + 1; if (failed !== 1'b1) fail_msg("guard_failed not failed");
        checks = checks + 1; if (reserve_ready !== 1'b0) fail_msg("guard_failed ready");
        @(negedge clk); guard_failed = 0;
        repeat (2) @(posedge clk); @(negedge clk);
        // Guard kill latches F.
        guard_kill = 1; @(posedge clk); @(negedge clk);
        checks = checks + 1; if (failed !== 1'b1) fail_msg("guard_kill not failed");
        checks = checks + 1; if (local_sticky !== 1'b1) fail_msg("guard_kill not sticky");
        checks = checks + 1; if (kill_request !== 1'b1) fail_msg("guard_kill no kill");
        guard_kill = 0;
        if (errors == 0) $display("TB_LEDGER: PASS checks=%0d errors=0", checks);
        else $display("TB_LEDGER: FAIL checks=%0d errors=%0d", checks, errors);
        $finish;
    end

    initial begin #20000000; $display("TB_LEDGER: FAIL watchdog"); $fatal(1); end
endmodule
