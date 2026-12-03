#!/usr/bin/env python3
"""nonconv_exec_mutants.py - mutation qualification of the author TB (and optionally the independent TB)
of eits_p10_nonconv_exec.

    nonconv_exec_mutants.py --out DIR --vec DIR [--indep-vec DIR] [--only M01,M05] [--jobs 2]
                            [--timeout 900] [--rtl FILE] [--list]

Every mutant is one textual change of the RTL (each 'old' string must occur exactly once).  The mutated RTL
is built with the author TB (tb_eits_p10_nonconv_exec.v, +FAILFAST) and run: FAIL / non-zero exit / no PASS
verdict = KILLED, PASS = SURVIVED.  With --indep-vec the independent TB (Verification/engine/
tb_p10_nonconv_exec.v) is run on the same mutant for comparison (vectors made by its own runner).
Parameter mutants carry extra TB defines (e.g. -DNC_WRMAX=64) and +SHORT.

Verdict line:  NC-MUTANTS: PASS killed=K/N tolerated=T   (every mutant not listed as tolerated is killed by the
author TB)  or  NC-MUTANTS: FAIL survivors=<ids>.  A TOLERATED mutant is a documented survivor: the change is
not observable at the ports within the contract (reason in the table below).

Everything is written below --out (never into the package).  At most --jobs simulations run at the same time.
Exit: 0 PASS, 1 FAIL, 2 usage/tool error, 4 BLOCKED (iverilog missing).  Python 3.9, standard library only.
"""
import argparse
import concurrent.futures as cf
import os
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True

# (id, description, old, new, extra TB defines, plusargs, tolerated-reason or None)
M = []


def add(mid, desc, old, new, defs=(), plus=(), tol=None):
    M.append((mid, desc, old, new, list(defs), list(plus), tol))


PROG_OLD = "prog_q <= rq_acc | rd_take | s3_go | wq_acc | (wr_done & wr_st) | fe_take |"
PEND_OLD = "wire prog_ev = rq_acc | rd_take | wq_acc | (wr_done & wr_st);"

# ---- control / protocol (the 38 mutants of the review, translated to the three-stage datapath)
add("M01", "3 outstanding read requests instead of 2",
    "((rq_cnt_q - rcv_cnt_q) < 3'd2);", "((rq_cnt_q - rcv_cnt_q) < 3'd3);")
add("M02", "rd_ready stays high after the last beat of the 7th request",
    "rd_ready_q <= !s1_valid_nx && (rcv_nx != 3'd7);", "rd_ready_q <= !s1_valid_nx;")
add("M03", "timer not cleared by an accepted read request", PEND_OLD,
    "wire prog_ev = rd_take | wq_acc | (wr_done & wr_st);")
add("M04", "timer not cleared by a write acknowledge", PEND_OLD,
    "wire prog_ev = rq_acc | rd_take | wq_acc;")
add("M05", "timer not cleared by an accepted write beat", PEND_OLD,
    "wire prog_ev = rq_acc | rd_take | (wr_done & wr_st);")
add("M06", "timer not cleared by a returned read beat", PEND_OLD,
    "wire prog_ev = rq_acc | wq_acc | (wr_done & wr_st);")
add("M07", "write byte enable bit 31 cleared",
    "assign wq_mask   = ext_busy ? ext_wq_mask  : m36_wq_mask;",
    "assign wq_mask   = (ext_busy ? ext_wq_mask : m36_wq_mask) & 32'h7FFF_FFFF;")
add("M08", "time-out one cycle later (limit + 1)",
    "wire tmo_hit = ev_act & pend & ~prog_ev & (tmo_q == TMO_LAST);",
    "wire tmo_hit = ev_act & pend & ~prog_ev & (tmo_q == TMO_LAST + 1'b1);",
    tol="1 cycle inside the [limit, limit+8] window: the contract fixes the limit, not the registered latency")
add("M09", "negative-byte detector blind on byte 17 of a beat",
    "rd_data[159], rd_data[151], rd_data[143], rd_data[135],", "rd_data[159], rd_data[151], 1'b0, rd_data[135],")
add("M10", "numeric fault not qualified by s1_valid (stale s1_neg_q)",
    "wire ev_num  = ev_act & ((s1_valid_q & s1_neg_q) | fe_fault |", "wire ev_num  = ev_act & ((s1_neg_q) | fe_fault |")
add("M11", "start while done pending is not an error",
    "wire start_bad    = nc_start && (run_st | wr_st | done_st);", "wire start_bad    = nc_start && (run_st | wr_st);")
add("M12", "geometry reject reports 0x0B instead of 0x02",
    "(ev_int | start_bad) ? FC_INT : FC_SHAPE;", "(ev_int | start_bad) ? FC_INT : FC_INT;")
add("M13", "rd_ready not dropped on a fault",
    "rq_valid_q <= 1'b0;  rd_ready_q <= 1'b0;  tmo_q <= {TW{1'b0}};", "rq_valid_q <= 1'b0;  tmo_q <= {TW{1'b0}};")
add("M14", "rq_valid not dropped on a fault",
    "rq_valid_q <= 1'b0;  rd_ready_q <= 1'b0;  tmo_q <= {TW{1'b0}};", "rd_ready_q <= 1'b0;  tmo_q <= {TW{1'b0}};")
add("M15", "stray write completion not detected",
    "(wr_done & (wr_out_q == 2'd0) & !wq_acc) |", "1'b0 |")
add("M16", "write pending (accept stall) not counted by the time-out",
    "wire pend    = rq_valid_q | (rd_wait & rd_ready_q) | wq_valid_w | (wr_out_q != 2'd0);",
    "wire pend    = rq_valid_q | (rd_wait & rd_ready_q) | (wr_out_q != 2'd0);")
add("M17", "write index counts offers, not accepts",
    "if (wq_acc) wr_idx_q <= wr_idx_q + 2'd1;", "if (wq_valid_w) wr_idx_q <= wr_idx_q + 2'd1;")
add("M18", "group number missing in the frontend tag (all groups tag 0)",
    ".in_tag({16'h4E58, node_q, 5'd0, smp_grp_q})", ".in_tag({16'h4E58, node_q, 5'd0, 3'd0})")
add("M19", "S3 stalls whenever the group register is full (performance mutant)",
    "wire        s3_go  = v2_q && !(c2_q && build_full_q);", "wire        s3_go  = v2_q && !build_full_q;")
add("M20", "write error only honoured together with the done pulse",
    "(wr_err & wr_st) | tmo_hit);", "(wr_err & wr_done & wr_st) | tmo_hit);")
add("M21", "read error acted on when presented (not when accepted)",
    "wire ev_dma  = ev_act & ((rd_take & rd_error) |", "wire ev_dma  = ev_act & ((rd_valid & rd_error) |")
add("M22", "frontend result mask check removed", "(fe_out_mask != 12'hFFF) |", "1'b0 |")
add("M23", "accumulator not cleared at start (stale after an aborted job)", "acc_q <= 13'd0;", "acc_q <= acc_q;")
add("M24", "destination alignment not checked",
    "wire align_ok = (nc_src_a_base[4:0] == 5'd0) && (nc_dst_base[4:0] == 5'd0);",
    "wire align_ok = (nc_src_a_base[4:0] == 5'd0);")
add("M25", "remainder step subtracts 128 instead of 127 (sum no longer preserved)",
    "assign rem_nxt[13*l +: 13] = big ? (rem - 13'd127) : 13'd0;", "assign rem_nxt[13*l +: 13] = big ? (rem - 13'd128) : 13'd0;")
add("M26", "timer cleared whenever rd_ready is low",
    "if (!ev_act || !pend || prog_ev) tmo_q <= {TW{1'b0}};", "if (!ev_act || !pend || prog_ev || !rd_ready_q) tmo_q <= {TW{1'b0}};")
add("M27", "completion not held: the done state leaves after one cycle",
    "ST_DONE: if (nc_done_ready) st_q <= ST_IDLE;", "ST_DONE: st_q <= ST_IDLE;")
add("M28", "request address stride 15 beats instead of 16",
    "if (rq_acc) rq_addr_q <= rq_addr_q + 27'd16;", "if (rq_acc) rq_addr_q <= rq_addr_q + 27'd15;")
add("M29", "rd_ready decided from the current S1 valid instead of the next one",
    "rd_ready_q <= !s1_valid_nx && (rcv_nx != 3'd7);", "rd_ready_q <= !s1_valid_q && (rcv_nx != 3'd7);")
add("M30", "S1 valid never cleared by the consumer (deadlock)",
    "wire       s1_valid_nx = rd_take | (s1_valid_q & ~s2_go);", "wire       s1_valid_nx = rd_take | s1_valid_q;")
add("M31", "frontend result group check removed", "(fe_out_group != out_cnt_q[2:0]) |", "1'b0 |")
add("M32", "frontend result tag check removed", "(fe_out_tag != exp_tag) |", "1'b0 |")
add("M33", "ninth frontend result check removed", "(out_cnt_q == 4'd8))) |", "1'b0)) |")
add("M34", "frontend done&busy check removed", "(fe_done & fe_busy));", "1'b0);")
add("M35", "wrong rd_last position check removed",
    "wire ev_int  = ev_act & ((rd_take & (rd_last != exp_last)) |", "wire ev_int  = ev_act & ((1'b0) |")
add("M36", "read beat without request check removed", "(rd_take & !rd_wait) |", "1'b0 |")
add("M37", "numeric fault from the frontend (fe_fault) not routed",
    "wire ev_num  = ev_act & ((s1_valid_q & s1_neg_q) | fe_fault |", "wire ev_num  = ev_act & ((s1_valid_q & s1_neg_q) |")
add("M38", "done_valid also raised in the FAULT state",
    "assign nc_done_valid = done_st | ext_done_valid;",
    "assign nc_done_valid = done_st | ext_done_valid | (st_q == ST_FAULT);")
add("M39", "frontend out_error flag not checked",
    "(out_take & (|fe_out_error)));", "1'b0);")

# ---- new logic of the fix round (split decode, S2/S3 pipeline, parameters)
add("N01", "split mask: one word too many belongs to the running channel",
    "assign lo_nxt[j] = (nlo_nxt > JJ);", "assign lo_nxt[j] = (nlo_nxt >= JJ);")
add("N02", "complete flag wrong for the beat that ends a channel exactly (rin 1)",
    "wire        cpl_nxt = (rin_q != 4'd0);", "wire        cpl_nxt = (rin_q > 4'd1);")
add("N03", "split sequence 0,7,6,.. instead of 0,8,7,..",
    "rin_q <= (rin_q == 4'd0) ? 4'd8 : rin_q - 4'd1;", "rin_q <= (rin_q == 4'd0) ? 4'd7 : rin_q - 4'd1;")
add("N04", "S2 overwritten while S3 is stalled by the full group register",
    "wire        s2_go  = s1_valid_q && (!v2_q || s3_go);", "wire        s2_go  = s1_valid_q;")
add("N05", "S2 valid never cleared (deadlock)",
    "wire       v2_nx       = s2_go | (v2_q & ~s3_go);", "wire       v2_nx       = s2_go | v2_q;")
add("N06", "S3 loads the low sum p instead of the high sum q into the next channel",
    "acc_q <= c2_q ? q2_q : s3_tot;", "acc_q <= c2_q ? p2_q : s3_tot;")
add("N07", "group register receives the old accumulator instead of acc + p",
    "if (c2_q) build_q <= {s3_tot, build_q[155:13]};", "if (c2_q) build_q <= {acc_q, build_q[155:13]};")
add("N08", "complete flag never travels to S2 (no channel is ever completed)",
    "c2_q <= s1_cpl_q;", "c2_q <= 1'b0;")
add("N09", "complete flag of S1 stuck at 1",
    "s1_cpl_q <= cpl_nxt;", "s1_cpl_q <= 1'b1;")
add("N10", "split mask of S1 stuck at all words low",
    "s1_lo_q  <= lo_nxt;", "s1_lo_q  <= 8'hFF;")
add("N11", "S2 masks taken from the previous beat (stale mask register)",
    "assign w_lo[10*j +: 10] = s1_lo_q[j] ? s1_w_q[10*j +: 10] : 10'd0;",
    "assign w_lo[10*j +: 10] = lo_nxt[j] ? s1_w_q[10*j +: 10] : 10'd0;")
add("N12", "processed-beat progress pulse removed", PROG_OLD, "prog_q <= rq_acc | rd_take | wq_acc | (wr_done & wr_st) | fe_take |",
    tol="progress for the internal S3 step is not a port-visible contract: read, write, sample and result pulses remain")
add("N13", "MAX_WR_OUT not clamped (64 truncates to 0: the write phase deadlocks)",
    "localparam integer  WRL_I      = (MAX_WR_OUT < 1) ? 1 : ((MAX_WR_OUT > 3) ? 3 : MAX_WR_OUT);",
    "localparam integer  WRL_I      = MAX_WR_OUT;", defs=["-DNC_WRMAX=64"], plus=["+SHORT"])
add("N14", "MAX_WR_OUT 0 not raised to 1 (write phase deadlocks)",
    "localparam integer  WRL_I      = (MAX_WR_OUT < 1) ? 1 : ((MAX_WR_OUT > 3) ? 3 : MAX_WR_OUT);",
    "localparam integer  WRL_I      = (MAX_WR_OUT > 3) ? 3 : MAX_WR_OUT;", defs=["-DNC_WRMAX=0"], plus=["+SHORT"])
add("N15", "outstanding-write limit ignored (MAX_WR_OUT 1 still lets three writes fly)",
    "wire wq_valid_w = wr_st && (wr_idx_q != 2'd3) && (wr_out_q < WR_LIM);",
    "wire wq_valid_w = wr_st && (wr_idx_q != 2'd3);", defs=["-DNC_WRMAX=1"], plus=["+SHORT"])
add("N16", "DMA_TIMEOUT 0 not clamped (part select out of order at elaboration)",
    "localparam integer  TMO_I      = (DMA_TIMEOUT < 1) ? 1 : DMA_TIMEOUT;",
    "localparam integer  TMO_I      = DMA_TIMEOUT;", defs=["-DNC_TMO=0"], plus=["+SHORT"])
add("N17", "time-out counter one bit too narrow (limit 1024 truncated to 511)",
    "localparam integer  TW         = $clog2(TMO_I + 1);", "localparam integer  TW         = $clog2(TMO_I) - 1;")
add("N18", "time-out counter one bit too narrow at DMA_TIMEOUT 2047",
    "localparam integer  TW         = $clog2(TMO_I + 1);", "localparam integer  TW         = $clog2(TMO_I) - 1;",
    defs=["-DNC_TMO=2047"], plus=["+SHORT"])


def sh(cmd, cwd, timeout):
    try:
        p = subprocess.run(cmd, cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout,
                           universal_newlines=True)
        return p.returncode, p.stdout
    except subprocess.TimeoutExpired as e:
        return 124, (e.stdout or "") if isinstance(e.stdout, str) else "TIMEOUT"


def first(lines, key):
    for ln in lines.splitlines():
        if ln.startswith(key) or key in ln[:40]:
            return ln.strip()[:100]
    return ""


def run_mutant(m, a, src, tb, indep):
    mid, desc, old, new, defs, plus, tol = m
    d = os.path.join(a.out, mid)
    os.makedirs(d, exist_ok=True)
    rtl = os.path.join(d, "eits_p10_nonconv_exec.v")
    open(rtl, "w").write(RTL_TEXT.replace(old, new) if old else RTL_TEXT)
    fe = os.path.join(src, "rtl_p10", "eits_p10_mean6x6_frontend.v")
    mv = os.path.join(src, "rtl_canonical", "eits_mean_vector.v")
    extra = [
        os.path.join(src, "rtl_p10", "eits_p10_nonconv_ext.v"),
        os.path.join(src, "rtl_p10", "eits_p10_mean2_frontend.v"),
        os.path.join(src, "rtl_p10", "eits_p10_upsample2x.v"),
        os.path.join(src, "rtl_canonical", "eits_add_vector.v"),
        os.path.join(src, "rtl_canonical", "eits_shared_numeric_domain.v"),
        os.path.join(src, "rtl_canonical", "eits_rq_transaction_shim.v"),
        os.path.join(src, "rtl_canonical", "eits_rq_transaction_shim_guarded_screen.v"),
        os.path.join(src, "rtl_canonical", "eits_compute_array.v"),
        os.path.join(src, "rtl_canonical", "eits_mac_pe.v"),
        os.path.join(src, "rtl_canonical", "eits_dot16.v"),
        os.path.join(src, "rtl_canonical", "eits_requant_lane.v"),
    ]
    res = {"id": mid, "desc": desc, "tol": tol}
    rc, out = sh(["iverilog", "-g2012", "-Wno-timescale", "-s", "tb_eits_p10_nonconv_exec"] + defs +
                 ["-o", os.path.join(d, "a.vvp"), tb, rtl, fe, mv] + extra, d, 300)
    if rc != 0:
        # an elaboration failure of the mutated RTL is a loud detection (parameter mutants)
        res["author"] = "KILLED"
        res["why"] = "build: " + first(out, "").replace("\n", " ")[:80]
    else:
        rc, out = sh(["vvp", os.path.join(d, "a.vvp"), "+VECDIR=" + a.vec, "+FAILFAST"] + plus, d, a.timeout)
        open(os.path.join(d, "a_run.log"), "w").write(out)
        ok = ("TB_P10_NONCONV_EXEC: PASS" in out) and rc == 0
        res["author"] = "SURVIVED" if ok else "KILLED"
        res["why"] = "" if ok else (first(out, "FAIL:") or "rc=%d" % rc)
    res["indep"] = "-"
    if indep and not defs:
        ie = indep
        rc, out = sh(["iverilog", "-g2012", "-Wno-timescale", "-s", "tb_p10_nonconv_exec", "-o", os.path.join(d, "i.vvp"),
                      os.path.join(ie, "tb_p10_nonconv_exec.v"), os.path.join(ie, "p10_nc_mem_model.v"), rtl, fe, mv] + extra, d, 300)
        if rc != 0:
            res["indep"] = "BUILD-FAIL"
        else:
            rc, out = sh(["vvp", os.path.join(d, "i.vvp"), "+VECDIR=" + a.indep_vec, "+FAILFAST"], d, a.timeout)
            open(os.path.join(d, "i_run.log"), "w").write(out)
            res["indep"] = "SURVIVED" if ("TB_P10_NONCONV_EXEC: PASS" in out and rc == 0) else "KILLED"
    return res


def main():
    here = os.path.dirname(os.path.abspath(__file__))
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--out", help="scratch directory (outside the package)")
    ap.add_argument("--vec", help="vector directory of the author TB (nonconv_exec_vectors.py --out)")
    ap.add_argument("--indep-vec", default=None, help="vector directory of the independent TB (optional)")
    ap.add_argument("--src", default=os.path.normpath(os.path.join(here, "..", "..")))
    ap.add_argument("--rtl", default=None)
    ap.add_argument("--only", default=None)
    ap.add_argument("--jobs", type=int, default=2)
    ap.add_argument("--timeout", type=int, default=900)
    ap.add_argument("--list", action="store_true")
    global RTL_TEXT
    a = ap.parse_args()
    if a.list:
        for m in M:
            print("%s  %s%s" % (m[0], m[1], "  [tolerated]" if m[6] else ""))
        return 0
    if not a.out or not a.vec:
        ap.error("--out and --vec are required")
    if shutil.which("iverilog") is None or shutil.which("vvp") is None:
        print("BLOCKED: iverilog/vvp not found")
        return 4
    src = a.src
    rtl_file = a.rtl or os.path.join(src, "rtl_p10", "eits_p10_nonconv_exec.v")
    RTL_TEXT = open(rtl_file).read()
    tb = os.path.join(src, "rtl_p10", "tb", "tb_eits_p10_nonconv_exec.v")
    indep = os.path.join(os.path.dirname(src), "Verification", "engine") if a.indep_vec else None
    for m in M:
        if RTL_TEXT.count(m[2]) != 1:
            print("NC-MUTANTS: FAIL: mutant %s: 'old' text occurs %d times in %s" % (m[0], RTL_TEXT.count(m[2]), rtl_file))
            return 2
    ids = set(a.only.split(",")) if a.only else None
    todo = [m for m in M if ids is None or m[0] in ids]
    os.makedirs(a.out, exist_ok=True)
    # baselines: the unmutated RTL must PASS for every (defines, plusargs) combination that is used, otherwise a
    # 'kill' could be a testbench build/vector problem
    combos = []
    for m in todo:
        key = (tuple(m[4]), tuple(m[5]))
        if key not in combos:
            combos.append(key)
    for bi, (defs, plus) in enumerate(combos):
        base = ("B%d" % bi, "baseline", "", "", list(defs), list(plus), None)
        r = run_mutant(base, a, src, tb, indep)
        print("BASELINE defs=%s plus=%s: author=%s indep=%s" % (list(defs), list(plus), r["author"], r["indep"]), flush=True)
        if r["author"] != "SURVIVED" or r["indep"] == "KILLED":
            print("NC-MUTANTS: FAIL: the unmutated RTL does not pass (%s) - see %s" % (r["why"], os.path.join(a.out, base[0])))
            return 2
    results = []
    with cf.ThreadPoolExecutor(max_workers=max(1, a.jobs)) as ex:
        futs = [ex.submit(run_mutant, m, a, src, tb, indep) for m in todo]
        for f in futs:
            r = f.result()
            results.append(r)
            print("MUT %s author=%s indep=%s | %s%s" % (r["id"], r["author"], r["indep"], r["desc"],
                                                       ("  <- " + r["why"]) if r["why"] else ""), flush=True)
    surv = [r for r in results if r["author"] == "SURVIVED"]
    bad = [r["id"] for r in surv if not r["tol"]]
    tol = [r["id"] for r in surv if r["tol"]]
    for r in surv:
        if r["tol"]:
            print("TOLERATED %s: %s" % (r["id"], r["tol"]))
    n = len(results)
    k = sum(1 for r in results if r["author"] == "KILLED")
    if a.indep_vec:
        ik = sum(1 for r in results if r["indep"] == "KILLED")
        ie = sum(1 for r in results if r["indep"] == "-")
        print("NC-MUTANTS: independent TB killed %d of %d mutants run against it (%d parameter mutants not run)"
              % (ik, n - ie, ie))
    if bad:
        print("NC-MUTANTS: FAIL killed=%d/%d survivors=%s" % (k, n, ",".join(bad)))
        return 1
    print("NC-MUTANTS: PASS killed=%d/%d tolerated=%d (%s)" % (k, n, len(tol), ",".join(tol)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
