#!/usr/bin/env python3
"""Mutation run for TB_LIFJOIN. Usage: mutation_lif_serial_join.py RTL.v TB.v OUTDIR

Each mutant is a copy of the RTL with one change (M14 = the async reset the Q5 review removed, so the pre-Q5 behaviour
is reproduced without git). A mutant is CAUGHT when the TB prints FAIL and vvp exits non-zero, SURVIVED when the TB
prints PASS, NO_VERDICT otherwise. Exit 0 only if every mutant is caught. M4/M9 lack an initial value and are caught by
X at power-up only; M4b/M9b/M15-M17 carry an initial value, so the mid-transaction reset checks must catch them.
"""
import sys, os, subprocess, concurrent.futures as cf, re
rtl, tb, out = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(out, exist_ok=True)
src = open(rtl).read()
HEAD = "    always @(posedge clk) begin\n        if (!rst_n) begin"
muts = []
def sub(name, old, new, init=None):
    assert src.count(old) == 1, (name, src.count(old))
    s = src.replace(old, new, 1)
    if init:
        assert s.count(HEAD) == 1
        s = s.replace(HEAD, "    initial begin %s end\n" % init + HEAD, 1)
    muts.append((name, s, None))
sub('M14_async_reset_restored', HEAD, "    always @(posedge clk or negedge rst_n) begin\n        if (!rst_n) begin")
sub('M1_group5_mask_01f', "wire [11:0] lane_mask=(group_q==3'd5) ? 12'h00f : 12'hfff;", "wire [11:0] lane_mask=(group_q==3'd5) ? 12'h01f : 12'hfff;")
sub('M2_tag_t_stuck', "t_q<=t_q+32'd1;", "t_q<=t_q;")
sub('M3_lifout_ready_drops_spike_cand', "assign lif_out_ready=retire_capacity && state_candidate_update_ready && spike_candidate_ready;", "assign lif_out_ready=retire_capacity && state_candidate_update_ready;")
sub('M4_reset_keeps_sticky_noinit', "            sticky_q<=1'b0;\n            diagnostic_valid_q<=1'b0;", "            diagnostic_valid_q<=1'b0;")
sub('M4b_reset_keeps_sticky_init0', "            sticky_q<=1'b0;\n            diagnostic_valid_q<=1'b0;", "            diagnostic_valid_q<=1'b0;", "sticky_q=1'b0;")
sub('M5_pixel_wrap_958', "if (pixel_q==10'd959) begin", "if (pixel_q==10'd958) begin")
sub('M6_retire_ignores_unanimity', "wire retire_fire=candidate_retire && unanimous_retire && !effective_kill;", "wire retire_fire=candidate_retire && !effective_kill;")
sub('M7_old_tail_not_canonical', "old_q<=group_q==3'd5 ? {128'd0,state_old_state[63:0]}\n                            : state_old_state;", "old_q<=state_old_state;")
sub('M8_reset_erases_setup', "            phase_q<=IDLE;\n            cfg_valid_q<=1'b0;", "            phase_q<=IDLE; setup_q<=874'd0;\n            cfg_valid_q<=1'b0;")
sub('M9_reset_keeps_lif_admitted_noinit', "            lif_admitted_q<=1'b0;\n            atomic_mismatch_q<=1'b0;", "            atomic_mismatch_q<=1'b0;")
sub('M9b_reset_keeps_lif_admitted_init0', "            lif_admitted_q<=1'b0;\n            atomic_mismatch_q<=1'b0;", "            atomic_mismatch_q<=1'b0;", "lif_admitted_q=1'b0;")
sub('M10_update_error_unmasked', "assign state_update_error=live_lif_error;", "assign state_update_error=lif_out_error;")
sub('M11_threshold_group1_wrong_triple', "3'd1: triple=cfg_values_q[(12+lane)*46 +: 46];", "3'd1: triple=cfg_values_q[(13+lane)*46 +: 46];")
sub('M12_selector_bit1', "assign hub_dense_req_selector={3'd0,pixel_q[0]};", "assign hub_dense_req_selector={3'd0,pixel_q[1]};")
sub('M13_rq_credit_expectation', "wire [2:0] expected_rq_credits=(rq_sent_q&&!lif_admitted_q) ? 3'd1 : 3'd0;", "wire [2:0] expected_rq_credits=(rq_sent_q) ? 3'd1 : 3'd0;")
sub('M15_reset_keeps_count_init0', "            count_q<=13'd0;\n            j_q<=32'd0;", "            j_q<=32'd0;", "count_q=13'd0;")
sub('M16_reset_keeps_diag_code_init0', "            diagnostic_code_q<=8'd0;\n", "", "diagnostic_code_q=8'd0;")
sub('M17_reset_keeps_reserved_init0', "            reserved_q<=1'b0;\n            lif_admitted_q<=1'b0;\n            atomic_mismatch_q<=1'b0;", "            lif_admitted_q<=1'b0;\n            atomic_mismatch_q<=1'b0;", "reserved_q=1'b0;")
# async RTL with the TB's rst_n glitches disabled: the other reset checks must still catch the async reset
tbtxt = open(tb).read(); assert tbtxt.count("gl_en = 1'b1;") == 1
muts.append(('M14b_async_reset_glitch_checks_off', muts[0][1], tbtxt.replace("gl_en = 1'b1;", "gl_en = 1'b0;")))
def run(m):
    name, rt, tbsrc = m
    d = f'{out}/{name}'; os.makedirs(d, exist_ok=True)
    open(d + '/dut.v', 'w').write(rt); tbf = tb
    if tbsrc is not None: tbf = d + '/tb.v'; open(tbf, 'w').write(tbsrc)
    c = subprocess.run(['iverilog', '-g2012', '-Wno-timescale', '-s', 'tb_eits_lif_serial_join', '-o', d + '/tb.vvp', tbf, d + '/dut.v'], capture_output=True, text=True)
    if c.returncode: return name, 'COMPILE_ERROR', '', c.stderr[:100]
    try:
        r = subprocess.run(['vvp', '-n', d + '/tb.vvp'], capture_output=True, text=True, timeout=200, cwd=d)
        log = r.stdout + r.stderr; rc = r.returncode
    except subprocess.TimeoutExpired as e:
        log = (e.stdout or b'').decode(errors='ignore') if e.stdout else ''; rc = 124
    open(d + '/run.log', 'w').write(log)
    first = next((l for l in log.splitlines() if re.search(r'TB_LIFJOIN: FAIL(\(inv\))? t=', l)), '')
    if 'TB_LIFJOIN: PASS' in log and rc == 0: v = 'SURVIVED'
    elif ('TB_LIFJOIN: FAIL' in log) and rc != 0: v = 'CAUGHT'
    else: v = 'NO_VERDICT'
    if name.startswith('M14b'):   # glitch checks are off: only the reset-between-edges check may count as the catch
        need = 'reset: control state unchanged until the clock edge (synchronous)'
        hit = next((l for l in log.splitlines() if need in l), '')
        if v == 'CAUGHT' and not hit: v = 'NO_VERDICT'
        first = hit or first
    return name, v, re.sub(r'^TB_LIFJOIN: ', '', first)[:110], f'rc={rc}'

res = []
with cf.ThreadPoolExecutor(max_workers=6) as ex:
    for r in ex.map(run, muts): res.append(r)
with open(out + '/mutation_summary.txt', 'w') as f:
    for r in res: f.write(' | '.join(r) + '\n')
    c = sum(1 for r in res if r[1] == 'CAUGHT')
    f.write(f'mutants: {len(res)}  caught: {c}  survived: {sum(1 for r in res if r[1]=="SURVIVED")}  no_verdict: {sum(1 for r in res if r[1]=="NO_VERDICT")}\n')
print(open(out + '/mutation_summary.txt').read())
sys.exit(0 if all(r[1] == 'CAUGHT' for r in res) else 1)
