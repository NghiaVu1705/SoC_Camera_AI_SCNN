#!/usr/bin/env python3
"""source_loader_mutants.py - mutation check of tb_eits_p10_source_loader (VM-15).

Applies deliberate single-point faults to a COPY of eits_p10_source_loader.v, builds the testbench
with Verilator (hub stub, --binary --timing) and runs the complete vector set + directed tests.  A
mutant is KILLED when the testbench reports FAIL / exits non-zero.  A surviving mutant is a hole
of the testbench and makes this tool exit 1.

usage: python3 -B source_loader_mutants.py --repo-root DIR --vecdir DIR --work DIR [--only NAME[,NAME]] [-j N]
Writes only below --work (outside the package).
"""
import argparse
import os
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True

# (name, old text, new text, what the fault models)
MUTANTS = [
    ("unit_dense", "(((gu % 4) == 0) && (LD < 8)) ? 1 : 0", "(((gu % 4) == 1) && (LD < 8)) ? 1 : 0",
     "dense-like lane drives unit 4l+1 instead of 4l"),
    ("rowbase_off", ": (g_rb_q + {6'b0, g_nw_q});", ": (g_rb_q + {6'b0, g_nw_q} + 11'd1);",
     "row base accumulates nw+1"),
    ("mask_off", "wire [NBYTE-1:0] bm_eff = (hd_nb != 2'd0) ? cj_bm_q : {NBYTE{1'b0}};", "wire [NBYTE-1:0] bm_eff = (hd_nb != 2'd0) ? {NBYTE{1'b1}} : {NBYTE{1'b0}};",
     "no zero padding: bytes outside the live columns leak"),
    ("amt_no_dummy", "+ {2'b00, g_alane_q[4:0]} + 7'd2\n", "+ {2'b00, g_alane_q[4:0]} + 7'd1\n",
     "funnel shift amount off by one byte"),
    ("par_inv", "(g_py_q[0] & g_dw_q)", "(~g_py_q[0] & g_dw_q)", "DW row parity inverted"),
    ("s1_words", "wire [2:0]  nw_s1   = {1'b0, sl_wp[5:4]} + {2'b0, |sl_wp[3:0]};", "wire [2:0]  nw_s1   = {1'b0, sl_wp[5:3]} + {2'b0, |sl_wp[2:0]};",
     "DENSE_S1 words per row = ceil(wp/8)"),
    ("left_wrong", "r1_left     <= left17[1:0];", "r1_left     <= 2'd0;", "left padding ignored"),
    ("commit_early", "assign commit_fire = end_pending_q && !slots_busy && !ov_q && !fault_q;", "assign commit_fire = end_pending_q && !slots_busy && !fault_q;",
     "commit while the last beat is still on the bus"),
    ("no_boundary", "wire        can_place = sel_rdy && !end_pending_q && !fault_q;", "wire        can_place = sel_rdy && !fault_q;",
     "next job placed before the previous one committed"),
    ("req_addr", "assign rq_addr  = {rq_a_q, 5'b00000};", "assign rq_addr  = {rq_a_q, 5'b00000} + 32'd32;", "request address off by one beat"),
    ("beats_one", "wire [1:0]  nb_g      = !has_data ? 2'd0 : (o_beats[0] ? 2'd2 : 2'd1);", "wire [1:0]  nb_g      = !has_data ? 2'd0 : 2'd1;",
     "straddling segments take one beat"),
    ("timeout_long", "localparam [10:0]  TMO_LAST = DMA_TIMEOUT[10:0] - 11'd1;", "localparam [10:0]  TMO_LAST = 11'd2000;", "DMA timeout 2,000 instead of 1,024"),
    ("hp_check", "wire hp_bad   = (sl_hp == 6'd0) || (sl_hp > 6'd24);", "wire hp_bad   = (sl_hp == 6'd0);", "hp > 24 not rejected"),
    ("lease_swap", "lease_q <= pool_sel ? f_gen1_q : f_gen0_q;", "lease_q <= pool_sel ? f_gen0_q : f_gen1_q;", "load_lease from the other pool"),
    ("sweep_short", "if (sw_row_q == 10'd1023) begin", "if (sw_row_q == 10'd1022) begin", "sweep stops one row early"),
    ("free_bypass", "assign act_go = (g_st_q == G_WAIT) && (f_free_q[g_pool_q] || sl_pool_free_pulse[g_pool_q]) && !fault_q;",
     "assign act_go = (g_st_q == G_WAIT) && (f_free_q[g_pool_q]) && !fault_q;", "activation one cycle late after the free pulse"),
    ("byte_enable", "assign load_a_byte_enable = {64{2'b11}};", "assign load_a_byte_enable = {64{2'b01}};", "byte enable 2'b01"),
    ("gen_zero", "f_gen0_q <= g_gen_q;", "f_gen0_q <= 64'd0;", "pool 0 generation not published"),
    ("data_msb", "assign m_dat[gu*16 +: 16] = (w_d & {16{ce_d}}) | (w_w & {16{ce_w}});", "assign m_dat[gu*16 +: 16] = ((w_d & {16{ce_d}}) | (w_w & {16{ce_w}})) ^ 16'h8000;",
     "pool word bit 15 inverted"),
    ("dw_unit", "localparam integer HAS_W = (gu < 24) ? 1 : 0;", "localparam integer HAS_W = (gu < 22) ? 1 : 0;", "DW lanes 11 cannot write"),
    ("crem", "wire [7:0]  crem_nx   = (g_crem_q > 8'd8) ? (g_crem_q - 8'd8) : 8'd0;", "wire [7:0]  crem_nx   = (g_crem_q > 8'd8) ? (g_crem_q - 8'd7) : 8'd0;",
     "plane-group channel count wrong"),
    ("ycur", "g_ycur_q  <= {g_oy_q[15], g_oy_q};", "g_ycur_q  <= {g_oy_q[15], g_oy_q} + 17'd1;", "row validity restarts at oy+1 on a new plane group"),
    ("skid_drop", "skid_v_q <= fi_v && !take && !fault_q;", "skid_v_q <= skid_v_q && !take && !fault_q;", "beat accepted while the funnel is blocked is lost"),
    ("code_hub", "ev_dma ? 8'h07 : ev_hub ? 8'h09 : ev_geom ? 8'h02 : 8'h0B", "ev_dma ? 8'h07 : ev_hub ? 8'h0A : ev_geom ? 8'h02 : 8'h0B",
     "wrong FAULT_INFO cause for a hub rejection"),
    ("pu_check", "wire        acc_pu_bad   = acc_ev && pu_q[sl_pool];", "wire        acc_pu_bad   = 1'b0;",
     "same pool requested twice is not detected"),
    ("free_check", "wire free_bad = (sl_pool_free_pulse[0] && pu_q[0]", "wire free_bad = 1'b0 && (sl_pool_free_pulse[0] && pu_q[0]",
     "free pulse during a load is not detected"),
    ("hub_check", "assign ev_hub  = ov_q && !load_ready;", "assign ev_hub  = 1'b0;", "hub load_ready low is not detected"),
    ("beat_check", "wire        beat_bad = c_seg && take && !fault_q && (fi_last != last_exp);", "wire        beat_bad = 1'b0;",
     "a misplaced rd_last is not detected"),
    ("stray_check", "wire       stray   = bus_xfer && (outst_q == 6'd0);", "wire       stray   = 1'b0;",
     "a beat without an outstanding request is not detected"),
    ("req_in_sweep", "assign sl_req_ready = (g_st_q == G_IDLE) && init_done_q && !fault_q && settled;",
     "assign sl_req_ready = (g_st_q == G_IDLE) && !fault_q && settled;", "a job is accepted while the reset sweep is still running"),
    ("tmo_idle", "if (outst_q != 6'd0 && !rd_valid) tmo_q <= tmo_q + 11'd1;", "if (!rd_valid) tmo_q <= tmo_q + 11'd1;",
     "DMA timeout counter keeps running while no request is outstanding"),
    ("order_swap", "if (!lane_last) begin\n                g_lane_q  <= g_lane_q + 4'd1;", "if (!lane_last && g_lane_q != 4'd5) begin\n                g_lane_q  <= g_lane_q + 4'd1;",
     "lane order broken after lane 5"),
]


def sh(cmd, cwd, log, timeout=None):
    """returns the exit status, 124 when the command was killed by the timeout (a hung mutant)"""
    with open(log, "w") as f:
        try:
            return subprocess.call(cmd, cwd=cwd, stdout=f, stderr=subprocess.STDOUT, timeout=timeout)
        except subprocess.TimeoutExpired:
            f.write("\nTIMEOUT after %ss\n" % timeout)
            return 124


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo-root", required=True)
    ap.add_argument("--vecdir", required=True)
    ap.add_argument("--work", required=True)
    ap.add_argument("--only", default="")
    a = ap.parse_args()
    root = os.path.abspath(a.repo_root)
    work = os.path.abspath(a.work)
    pkg = os.path.dirname(root)
    if work == pkg or work.startswith(pkg + os.sep):
        sys.exit("refusing to work inside the package")
    os.makedirs(work, exist_ok=True)
    p10 = os.path.join(root, "src", "rtl_p10")
    rtl = open(os.path.join(p10, "eits_p10_source_loader.v")).read()
    slot = os.path.join(p10, "eits_p10_source_loader_slot.v")
    tb = os.path.join(p10, "tb", "tb_eits_p10_source_loader.v")
    only = set(x for x in a.only.split(",") if x)
    survivors, killed = [], []
    for name, old, new, what in MUTANTS:
        if only and name not in only:
            continue
        if rtl.count(old) != 1:
            print("MUTANT %-14s SKIP (pattern matches %d times)" % (name, rtl.count(old)))
            survivors.append(name + "(pattern)")
            continue
        d = os.path.join(work, name)
        shutil.rmtree(d, ignore_errors=True)
        os.makedirs(d)
        mf = os.path.join(d, "eits_p10_source_loader.v")
        open(mf, "w").write(rtl.replace(old, new))
        cmd = ["verilator", "--binary", "--timing", "-DSL_TB_NOHUB", "-Wno-fatal", "-Wno-lint", "-Wno-style",
               "-Wno-TIMESCALEMOD", "-Wno-WIDTH", "--top-module", "tb_eits_p10_source_loader", "-Mdir", "obj",
               "-o", "tb_mut", "-j", "2", tb, mf, slot]
        if sh(cmd, d, os.path.join(d, "build.log")) != 0:
            print("MUTANT %-14s BUILD FAILED (see %s)" % (name, os.path.join(d, "build.log")))
            survivors.append(name + "(build)")
            continue
        rc = sh([os.path.join(d, "obj", "tb_mut"), "+VECDIR=" + a.vecdir], d, os.path.join(d, "run.log"), timeout=240)
        txt = open(os.path.join(d, "run.log")).read()
        verdict = [l for l in txt.splitlines() if l.startswith("TB_P10_SOURCE_LOADER: PASS") or l.startswith("TB_P10_SOURCE_LOADER: FAIL")]
        if rc == 0 and verdict and "PASS" in verdict[-1]:
            # stress configuration of the same bench: DDR stalls, delayed free pulses (pool-wait ordering, T6)
            rc = sh([os.path.join(d, "obj", "tb_mut"), "+VECDIR=" + a.vecdir, "+LAT=4", "+STALL=30", "+RQSTALL=30",
                     "+CDELAY=300", "+DDELAY=6", "+NODIRECTED=1"], d, os.path.join(d, "run_stress.log"), timeout=240)
            txt = open(os.path.join(d, "run_stress.log")).read()
            verdict = [l for l in txt.splitlines() if l.startswith("TB_P10_SOURCE_LOADER: PASS") or l.startswith("TB_P10_SOURCE_LOADER: FAIL")]
        first_err = next((l for l in txt.splitlines() if "ERROR" in l or "FAIL" in l), "")
        if rc != 0 or not verdict or "FAIL" in verdict[-1]:
            print("MUTANT %-14s KILLED   (%s) %s" % (name, what, first_err[:110]))
            killed.append(name)
        else:
            print("MUTANT %-14s SURVIVED (%s)  %s" % (name, what, verdict[-1]))
            survivors.append(name)
    print("MUTANTS: killed %d, survived %d %s" % (len(killed), len(survivors), survivors))
    sys.exit(0 if not survivors else 1)


if __name__ == "__main__":
    main()
