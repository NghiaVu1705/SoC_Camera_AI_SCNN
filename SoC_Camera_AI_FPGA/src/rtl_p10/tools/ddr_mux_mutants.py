#!/usr/bin/env python3
"""ddr_mux_mutants.py - negative controls for tb_eits_p10_ddr_mux (Phase 12 WP4).

Writes one mutant of eits_p10_ddr_mux.v per entry of MUTANTS into <out>/mNN_<name>.v (plus <out>/list.txt, one
"file|description|expected-killer" line per mutant).  Every mutation replaces ONE exact text of the source by a faulty
one; the script stops when a text does not occur exactly once, so a refactoring of the RTL cannot silently turn a mutant
into a no-op.  tools/run_ddr_mux_tb.sh mutants builds the testbench against every mutant: all of them must FAIL
(a surviving mutant is a hole of the testbench).

usage: ddr_mux_mutants.py --src <eits_p10_ddr_mux.v> --out <dir> [--which mux|dp]
(--which dp: mutants of eits_p10_dp_reset.v, --src then names that file)
"""
import argparse
import os
import sys

# (name, description, old text, new text, phase of the TB that must catch it)
MUTANTS = [
    ("cap_off", "per-requester outstanding caps disabled",
     "assign cap_lt[gi]   = (c_q < capr);", "assign cap_lt[gi]   = 1'b1;", "T3"),
    ("cap_wrong_const", "R3 uses the cap of R2",
     "3: cap_of = CAP3;", "3: cap_of = CAP2;", "T3"),
    ("tag_limit_off", "total outstanding limit (tag FIFO) disabled",
     "wire         tag_ok  = (tag_cnt_q < TAGD_C);", "wire         tag_ok  = 1'b1;", "T3"),
    ("r0_gate_off", "R0 grant gating (previous request consumed) removed",
     "wire         r0_free = (R0_FIFO_DEPTH == 0) ? 1'b1 : (cnt_zero[0] & ~sl_vld_q[0] & ~r0_ne_q);",
     "wire         r0_free = 1'b1;", "T5/T6"),
    ("rr_fixed", "round robin replaced by fixed priority",
     "else if (any_grant) rr_mask_q <= {|grant[3:0], |grant[2:0], |grant[1:0], grant[0], 1'b0};",
     "else if (any_grant) rr_mask_q <= 5'b11111;", "T4"),
    ("skid_overwrite", "request slice accepts a request while the skid entry is full",
     "wire         slot_ok = ~s_v_q;", "wire         slot_ok = 1'b1;", "T6"),
    ("id_encode", "requester id of R4 encoded as R1",
     "wire [2:0]   sel_id = {grant[4], (grant[2] | grant[3]), (grant[1] | grant[3])};",
     "wire [2:0]   sel_id = {1'b0, (grant[2] | grant[3]), (grant[1] | grant[3] | grant[4])};", "T6"),
    ("beats_shift", "beats of the request taken from the wrong bit field",
     "sel_beats = sel_beats | ({BEATW{grant[ri]}} & rq_b_f[ri*8 +: BEATW]);",
     "sel_beats = sel_beats | ({BEATW{grant[ri]}} & rq_b_f[ri*8 + 1 +: BEATW]);", "T1"),
    ("master_beats_off", "master read request carries beats + 1",
     "assign mem_rd_req_beats = {{(16-BEATW){1'b0}}, o_b_q};",
     "assign mem_rd_req_beats = {{(16-BEATW){1'b0}}, o_b_q} + 16'd1;", "T1"),
    ("master_addr_bit", "master read address bit 5 forced to 0",
     "assign mem_rd_req_addr  = {o_a_q, 5'd0};", "assign mem_rd_req_addr  = {o_a_q[26:1], 1'b0, 5'd0};", "T1"),
    ("req_slice_no_hold", "request output stage drops the request without master ready",
     "wire              o_pop = o_v_q & mem_rd_req_ready;", "wire              o_pop = o_v_q;", "T6"),
    ("tag_pop_every_beat", "tag FIFO popped on every beat instead of the last",
     "if (m_last_ev) tag_rp_q <= tag_rp_q + TAG_ONE;", "if (m_take & tag_ne_q) tag_rp_q <= tag_rp_q + TAG_ONE;", "T1"),
    ("tag_beats_wrong", "tag FIFO stores beats + 1",
     "if (push) tag_mem[tag_wp_q] <= {sel_beats, sel_id};", "if (push) tag_mem[tag_wp_q] <= {sel_beats + BEAT_ONE, sel_id};", "T1"),
    ("slice_pop_ignores_ready", "return slice emptied without the requester ready (R1)",
     "(|(sl_vld_q[4:1] & {rd_ready_4, rd_ready_3, rd_ready_2, rd_ready_1}))",
     "(|(sl_vld_q[4:1] & {rd_ready_4, rd_ready_3, rd_ready_2, 1'b1}))", "T6"),
    ("r0_hol", "R0 FIFO mode waits for the R0 consumer (head-of-line blocking returns)",
     "wire              r0_take   = sl_vld_q[0] & ((R0_FIFO_DEPTH == 0) ? rd_ready_0 : ~r0_full);",
     "wire              r0_take   = sl_vld_q[0] & rd_ready_0;", "T5"),
    ("r0_last_lost", "R0 FIFO loses the last flag",
     "if (push_r0) mem[wp_q] <= {sl_err_q, sl_last_q, sl_data_q};",
     "if (push_r0) mem[wp_q] <= {sl_err_q, 1'b0, sl_data_q};", "T1"),
    ("r0_error_lost", "R0 FIFO loses the error flag",
     "if (push_r0) mem[wp_q] <= {sl_err_q, sl_last_q, sl_data_q};",
     "if (push_r0) mem[wp_q] <= {1'b0, sl_last_q, sl_data_q};", "T7"),
    ("r0_pop_no_ready", "R0 FIFO popped without the consumer ready",
     "wire             pop_r0  = r0_ne_q & rd_ready_0;", "wire             pop_r0  = r0_ne_q;", "T1/T5"),
    ("r0_no_flush", "R0 FIFO not flushed by abort",
     "if (!rst_n || flush) begin\n                    wp_q", "if (!rst_n) begin\n                    wp_q", "T8"),
    ("slice_no_flush", "return slice not flushed by abort",
     "        else if (flush)      sl_vld_q <= 5'b0;\n", "", "T8"),
    ("orphan_cnt_stuck", "orphan requests never decrement the outstanding counters",
     "wire [4:0] dec_v = {5{m_last_ev}} & head_oh;", "wire [4:0] dec_v = {5{m_last_ev & ~abort_active_q}} & head_oh;", "T8"),
    ("bc_no_reset", "beat counter not restarted at the last beat",
     "else if (m_take & tag_ne_q) bc_q <= mem_rd_data_last ? BEAT_ONE : (bc_q + BEAT_ONE);",
     "else if (m_take & tag_ne_q) bc_q <= (bc_q + BEAT_ONE);", "T1"),
    ("chk_last_off", "mem_rd_data_last position check disabled",
     "wire ev_bad_last   = (CHECK_PROTO != 0) & m_deliver & ~mem_rd_data_error & (mem_rd_data_last != last_exp);",
     "wire ev_bad_last   = 1'b0;", "T10c"),
    ("stray_beat_off", "read beat without request not flagged",
     "wire ev_stray_beat = mem_rd_data_valid & mem_rd_data_ready & ~tag_ne_q;", "wire ev_stray_beat = 1'b0;", "T10b"),
    ("stray_done_off", "write completion without request not flagged",
     "wire ev_stray_done = mem_wr_rsp_done & ~wtag_ne_q;", "wire ev_stray_done = 1'b0;", "T10d"),
    ("wr_long_off", "write request longer than 16 beats not flagged",
     "wire ev_wr_long    = (CHECK_PROTO != 0) & wq_acc & ~m_last & (wbc_q == WR_LASTB);", "wire ev_wr_long    = 1'b0;", "T10e"),
    ("wr_seq_off", "non consecutive write addresses not flagged",
     "wire ev_wr_seq     = (CHECK_PROTO != 0) & wq_acc & wr_open_q & (m_addr != (wo_a_q + 27'd1));", "wire ev_wr_seq     = 1'b0;", "T10e"),
    ("bad_req_off", "illegal beat count not flagged",
     "wire ev_bad_req    = bad_grant;", "wire ev_bad_req    = 1'b0;", "T10a"),
    ("bad_req_forwarded", "illegal request forwarded to the master",
     "wire         push      = any_grant & ~bad_grant;", "wire         push      = any_grant;", "T10a"),
    ("fault_sticky", "fault never cleared at the end of an abort sequence",
     "end else if (abort_active_q & drain_done) begin\n            fault_q <= 1'b0;", "end else if (1'b0) begin\n            fault_q <= 1'b0;", "T10"),
    ("fault_code", "wrong fault code",
     "assign fault_code = fault_q ? 8'h0B : 8'h00;", "assign fault_code = fault_q ? 8'h0A : 8'h00;", "T10"),
    ("progress_no_data", "progress ignores read data beats",
     "progress_q <= (mem_rd_req_valid & mem_rd_req_ready) | m_take | (mem_wr_valid & mem_wr_ready) | mem_wr_rsp_done;",
     "progress_q <= (mem_rd_req_valid & mem_rd_req_ready) | (mem_wr_valid & mem_wr_ready) | mem_wr_rsp_done;", "any"),
    ("mask_inverted", "write mask inverted (native polarity) at the master",
     "assign mem_wr_mask  = wo_m_q;", "assign mem_wr_mask  = ~wo_m_q;", "T2c"),
    ("term_mask_kept", "terminator beat keeps the old mask (would overwrite memory)",
     "wo_m_q <= 32'd0;\n            wo_l_q <= 1'b1;", "wo_m_q <= wo_m_q;\n            wo_l_q <= 1'b1;", "T8"),
    ("term_addr_same", "terminator beat keeps the old address",
     "wo_a_q <= wo_a_q + 27'd1;", "wo_a_q <= wo_a_q;", "T8"),
    ("term_off", "cut write request is not terminated",
     "wire term_go = abort_active_q & wr_open_q & out_free;", "wire term_go = 1'b0;", "T8"),
    ("done_route_by_sel", "completions routed by the live select instead of the oldest request",
     "wire [1:0] wtag_head = wtag_mem[wtag_rp_q];", "wire [1:0] wtag_head = eff_q;", "T6"),
    ("err_not_forwarded", "write error of W2 not forwarded",
     "assign wr_err_2  = mem_wr_rsp_error & wr_rt & (wtag_head == 2'd2);", "assign wr_err_2  = 1'b0;", "T7"),
    ("wr_cap_off", "outstanding write limit disabled",
     "wire        wtag_ok  = (wtag_cnt_q < WRCAP_C);", "wire        wtag_ok  = 1'b1;", "T3"),
    ("sel_not_sticky", "write select follows wr_sel in the middle of a request",
     "else if (!wr_open_nx) eff_q <= wr_sel;", "else eff_q <= wr_sel;", "T6"),
    ("wr_ready_no_free", "write beat accepted while the output register is busy",
     "wire        wr_can   = out_free & (wr_open_q | wtag_ok) & ~abort_active_q;",
     "wire        wr_can   = (wr_open_q | wtag_ok) & ~abort_active_q;", "T6"),
    ("wo_last_stuck", "output register last flag stuck at 1",
     "            wo_m_q <= m_mask;\n            wo_l_q <= m_last;", "            wo_m_q <= m_mask;\n            wo_l_q <= 1'b1;", "T6"),
    ("mux_data_w2", "write data mux: source 2 reads source 1",
     "2'd2:    begin m_valid = wq_valid_2; m_addr = wq_addr_2[31:5]; m_data = wq_data_2;",
     "2'd2:    begin m_valid = wq_valid_2; m_addr = wq_addr_2[31:5]; m_data = wq_data_1;", "T2c"),
    ("mux_addr_w3", "write address mux: source 3 reads source 2",
     "default: begin m_valid = wq_valid_3; m_addr = wq_addr_3[31:5];",
     "default: begin m_valid = wq_valid_3; m_addr = wq_addr_2[31:5];", "T6"),
    ("wr_during_abort", "write beats accepted while aborting",
     "wire        wr_can   = out_free & (wr_open_q | wtag_ok) & ~abort_active_q;",
     "wire        wr_can   = out_free & (wr_open_q | wtag_ok);", "T8"),
    ("rd_during_abort", "read requests granted while aborting",
     "wire [4:0]   elig    = rq_valid_v & cap_ok & {5{slot_ok & tag_ok & ~abort_active_q}};",
     "wire [4:0]   elig    = rq_valid_v & cap_ok & {5{slot_ok & tag_ok}};", "T8"),
    ("done_delivered_in_abort", "orphan write completions delivered to the sources",
     "wire       wr_rt     = wtag_ne_q & ~abort_active_q;", "wire       wr_rt     = wtag_ne_q;", "T8"),
    ("drain_ignores_writes", "abort sequence ends without waiting for the write completions",
     "wire drain_done = ~abort_req & (tag_cnt_q == 6'd0) & ~wr_busy;", "wire drain_done = ~abort_req & (tag_cnt_q == 6'd0);", "T8"),
    ("idle_ignores_writes", "idle ignores outstanding writes",
     "assign idle    = ~(abort_active_q | wr_busy |", "assign idle    = ~(abort_active_q |", "T1"),
    ("idle_includes_r0", "idle waits for R0",
     "assign idle    = ~(abort_active_q | wr_busy |", "assign idle    = ~(abort_active_q | wr_busy | (~cnt_zero[0]) |", "T1"),
    ("r0_idle_no_fifo", "r0_idle ignores the R0 FIFO content",
     "assign r0_idle = cnt_zero[0] & ~sl_vld_q[0] & ~r0_ne_q;", "assign r0_idle = cnt_zero[0] & ~sl_vld_q[0];", "T5"),
    ("rd_outstanding_off", "rd_outstanding off by one",
     "assign rd_outstanding = tag_cnt_q;", "assign rd_outstanding = tag_cnt_q + 6'd1;", "T1"),
    ("wr_outstanding_no_open", "wr_outstanding ignores the open request",
     "assign wr_outstanding = wtag_cnt_q + {5'd0, wr_open_q};", "assign wr_outstanding = wtag_cnt_q;", "T6"),
    ("wpush_first_beat", "write completion tag pushed with the first beat of a request",
     "wire wpush   = (wq_acc & m_last) | term_go;", "wire wpush   = (wq_acc & ~wr_open_q) | term_go;", "T6"),
    ("wo_valid_drop", "write output register dropped without master ready",
     "end else if (wo_v_q & mem_wr_ready) begin\n                wo_v_q    <= 1'b0;", "end else if (wo_v_q) begin\n                wo_v_q    <= 1'b0;", "T6"),
    ("rd_error_cleared", "read error flag not delivered with the beat",
     "sl_err_q  <= mem_rd_data_error;", "sl_err_q  <= 1'b0;", "T7"),
    ("master_addr_hi", "master read address bit 31 dropped",
     "assign mem_rd_req_addr  = {o_a_q, 5'd0};", "assign mem_rd_req_addr  = {1'b0, o_a_q[25:0], 5'd0};", "T11"),
    ("wo_addr_hi", "master write address bit 31 dropped",
     "assign mem_wr_addr  = {wo_a_q, 5'd0};", "assign mem_wr_addr  = {1'b0, wo_a_q[25:0], 5'd0};", "T11"),
    ("mux_addr_w0_hi", "write source 0: address bit 31 dropped in the multiplexer",
     "m_valid = wq_valid_0; m_addr = wq_addr_0[31:5];", "m_valid = wq_valid_0; m_addr = {1'b0, wq_addr_0[30:5]};", "T11"),
    ("rq_addr_hi_r3", "requester 3: address bit 31 dropped",
     "rq_addr_4[31:5], rq_addr_3[31:5], rq_addr_2[31:5]", "rq_addr_4[31:5], {1'b0, rq_addr_3[30:5]}, rq_addr_2[31:5]", "T11"),
    ("wr_data_msb", "master write data bit 255 stuck at 0",
     "assign mem_wr_data  = wo_d_q;", "assign mem_wr_data  = {1'b0, wo_d_q[254:0]};", "T6"),
    ("rd_data_lsb", "shared read bus bit 0 stuck at 0",
     "assign rd_data    = sl_data_q;", "assign rd_data    = {sl_data_q[255:1], 1'b0};", "T6"),
    ("r0_data_msb", "R0 data bit 255 stuck at 0",
     "assign rd0_data   = head_r0[255:0];", "assign rd0_data   = {1'b0, head_r0[254:0]};", "T6"),
    ("wr_mask_bit0", "master write mask bit 0 stuck at 1",
     "assign mem_wr_mask  = wo_m_q;", "assign mem_wr_mask  = {wo_m_q[31:1], 1'b1};", "T6"),
    ("drain_ignores_reads", "abort sequence ends without waiting for the read returns (orphans)",
     "wire drain_done = ~abort_req & (tag_cnt_q == 6'd0) & ~wr_busy;", "wire drain_done = ~abort_req & ~wr_busy;", "T8b"),
    ("abort_no_block", "abort does not block new grants / write beats",
     "else        abort_active_q <= abort_req | (abort_active_q & ~drain_done);", "else        abort_active_q <= (abort_active_q & ~drain_done);", "T8"),
    ("flush_late", "return slice and R0 FIFO flushed one cycle after the abort",
     "wire        flush = abort_req | abort_active_q;", "wire        flush = abort_active_q;", "T8"),
    ("rr_one_hot_mask", "round robin mask only prefers the requester after the last granted one (starvation of the others)",
     "else if (any_grant) rr_mask_q <= {|grant[3:0], |grant[2:0], |grant[1:0], grant[0], 1'b0};",
     "else if (any_grant) rr_mask_q <= {grant[3:0], 1'b0};", "T4"),
    ("term_no_tag", "terminator request is not registered in the write completion tag FIFO",
     "wire wpush   = (wq_acc & m_last) | term_go;", "wire wpush   = (wq_acc & m_last);", "T8"),
    ("wr_busy_no_open", "an open write request does not count as busy",
     "wire wr_busy    = (wtag_cnt_q != 6'd0) | wr_open_q;", "wire wr_busy    = (wtag_cnt_q != 6'd0);", "T6"),
    ("wbc_no_reset", "write beat counter not restarted at the last beat",
     "wbc_q     <= m_last ? {BEATW{1'b0}} : (wbc_q + BEAT_ONE);", "wbc_q     <= (wbc_q + BEAT_ONE);", "T6"),
    ("rd_last_stuck", "shared bus last flag stuck at 1",
     "assign rd_last    = sl_last_q;", "assign rd_last    = 1'b1;", "T6"),
]

DP_MUTANTS = [
    ("stretch_short", "soft reset stretch one cycle too short",
     "wire [CW-1:0] cnt_nx = soft_reset ? STRETCH_C : ", "wire [CW-1:0] cnt_nx = soft_reset ? (STRETCH_C - ONE_C) : ", "directed"),
    ("stretch_long", "soft reset stretch one cycle too long",
     "wire [CW-1:0] cnt_nx = soft_reset ? STRETCH_C : ", "wire [CW-1:0] cnt_nx = soft_reset ? (STRETCH_C + ONE_C) : ", "directed"),
    ("no_powerup_stretch", "no stretch after power-up / global reset",
     "cnt_q <= STRETCH_C;", "cnt_q <= {CW{1'b0}};", "directed"),
    ("no_retrigger", "soft reset ignored while the stretch is running",
     "wire [CW-1:0] cnt_nx = soft_reset ? STRETCH_C : ", "wire [CW-1:0] cnt_nx = (soft_reset & (cnt_q == {CW{1'b0}})) ? STRETCH_C : ", "retrigger"),
    ("busy_no_soft", "dp_rst_busy does not show the pulse cycle",
     "assign dp_rst_busy = p_q | soft_reset;", "assign dp_rst_busy = p_q;", "pulse"),
    ("p_not_inverse", "dp_rst is not the inverse of dp_rst_n",
     "p_q   <= ~rel_nx;", "p_q   <= rel_nx;", "model"),
    ("release_early", "dp_rst_n released one cycle early",
     "n_q   <= rel_nx;", "n_q   <= (cnt_nx <= ONE_C);", "model"),
    ("powerup_short", "power-up / global reset stretch one cycle too short",
     "if (!rst_n) begin\n            cnt_q <= STRETCH_C;", "if (!rst_n) begin\n            cnt_q <= STRETCH_C - ONE_C;", "reset"),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--which", default="mux", choices=("mux", "dp"))
    a = ap.parse_args()
    src = open(a.src).read()
    os.makedirs(a.out, exist_ok=True)
    lines = []
    table = MUTANTS if a.which == "mux" else DP_MUTANTS
    for i, (name, desc, old, new, killer) in enumerate(table):
        n = src.count(old)
        if n != 1:
            print("ERROR: mutant %s: pattern occurs %d times (need exactly 1): %r" % (name, n, old[:70]), file=sys.stderr)
            return 2
        if old == new:
            print("ERROR: mutant %s: replacement equals the original" % name, file=sys.stderr)
            return 2
        fn = "m%02d_%s.v" % (i + 1, name)
        with open(os.path.join(a.out, fn), "w") as f:
            f.write(src.replace(old, new))
        lines.append("%s|%s|%s" % (fn, desc, killer))
    with open(os.path.join(a.out, "list.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    print("%d mutants written to %s" % (len(table), a.out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
