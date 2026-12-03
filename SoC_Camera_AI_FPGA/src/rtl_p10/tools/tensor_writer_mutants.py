#!/usr/bin/env python3
"""tensor_writer_mutants.py - negative controls of the tensor writer / head writer testbenches (VM-13 / VM-17).

    tensor_writer_mutants.py --out DIR --vecdir VEC [--only NAME[,NAME]] [--list] [--jobs 2]

The special name 'baseline' (always run first in a full campaign, selectable with --only) is the control: the
unmodified RTL goes through the same builds and runs and EVERY run must PASS (a failing baseline means the kill
verdicts of the campaign are void).

Every mutant is a one-line change of eits_p10_tensor_writer.v or eits_p10_head_writer.v (a copy in DIR, the package
files are never touched).  The mutated RTL is built into the unchanged testbench and run on a set of vectors; a
mutant must make at least one run FAIL ('KILLED'); a 'SURVIVED' mutant is a hole of the testbench and the tool
exits with status 1.  Head-writer mutants are run on tb_eits_p10_head_writer (Icarus) and on the HEAD cases of
tb_eits_p10_tensor_writer; tensor-writer mutants on the S8 / HEAD / injection / ring cases of the latter
(Verilator --binary --timing, -O0 build).  Needs: verilator, iverilog, the vendor model (GOWIN env, default
/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE) and the vectors of tensor_writer_gen.py.
"""
import argparse
import concurrent.futures
import os
import re
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
SRC = os.path.normpath(os.path.join(HERE, "..", "..", ".."))        # SoC_Camera_AI_FPGA
RTLP = os.path.join(SRC, "src", "rtl_p10")
CANON = os.path.join(SRC, "src", "rtl_canonical")
GOWIN = os.environ.get("GOWIN", "/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE")

TW = "eits_p10_tensor_writer.v"
HW = "eits_p10_head_writer.v"

# (name, file, old, new, expected-to-be-caught-by)
MUT = [
    ("tw_rot_bit0", TW, "wire [127:0] rot0  = a_q4[0] ?", "wire [127:0] rot0  = 1'b0 ?"),
    ("tw_rot_bit3", TW, "wire [127:0] rot3  = a_q4[3] ?", "wire [127:0] rot3  = a_q4[2] ?"),
    ("tw_mask_shift", TW, "{32'd0, j_tmask_q} << a_addr_q[4:0];", "{32'd0, j_tmask_q} << a_addr_q[3:0];"),
    ("tw_mask_beat1", TW, "a_ph_q ? {16'd0, m48[47:32]} : m48[31:0];", "a_ph_q ? m48[31:0] : m48[31:0];"),
    ("tw_beat1_addr", TW, "{a_addr_q[31:5] + {26'd0, a_ph_q}, 5'd0}", "{a_addr_q[31:5], 5'd0}"),
    ("tw_two_beat_cmp", TW, "cap_two   = cap_two_sum > 6'd32;", "cap_two   = cap_two_sum > 6'd33;"),
    ("tw_lane_stride", TW, "lane_addr_q <= lane_addr_q + p_q;", "lane_addr_q <= lane_addr_q + p_q + 32'd1;"),
    ("tw_row_gp_pixel", TW, "if (s8_take && (px_x_q == 4'd0)) stg_gp_q <= rsp_global_pixel;",
     "if (s8_take && (px_x_q == 4'd1)) stg_gp_q <= rsp_global_pixel;"),
    ("tw_copy_no_wait", TW, "wire        copy_start = stg_pend_q && !fl_act_q && addr_rdy_q;",
     "wire        copy_start = stg_pend_q && addr_rdy_q;"),
    ("tw_useful_plus1", TW, ": {9'd0, popcnt12(rsp_lane_mask)});", ": {9'd0, popcnt12(rsp_lane_mask)} + 13'd1);"),
    ("tw_done_early", TW, " && !w0_v_q && (w0_out_q == 6'd0);", " && !w0_v_q;"),
    ("tw_tag_static", TW, "dr_tag_q <= dr_tag_q + 32'd1;", "dr_tag_q <= dr_tag_q;"),
    ("tw_tmask", TW, "(16'd1 << tw_tw) - 16'd1;", "(16'd1 << tw_tw) - 16'd2;"),
    ("tw_base_dropped", TW, "SU_B: base12_q <= su_sum;", "SU_B: base12_q <= su_acc_q;"),
    ("tw_group_offset", TW, "wire [6:0]   g12_j  = {j_group_q, 3'b000} + {1'b0, j_group_q, 2'b00};",
     "wire [6:0]   g12_j  = {j_group_q, 3'b000};"),
    ("tw_pcache_h", TW, "(tw_H == pc_h_q) && (tw_W == pc_w_q);", "(tw_W == pc_w_q);"),
    ("tw_pcache_stale", TW, "wire         pc_hit = pc_v_q && (tw_H == pc_h_q) && (tw_W == pc_w_q);", "wire         pc_hit = pc_v_q;"),
    ("tw_pcache_w", TW, "(tw_H == pc_h_q) && (tw_W == pc_w_q);", "(tw_H == pc_h_q);"),
    ("tw_mask_polarity", TW, "assign wq_mask_w0  = w0_m_q;", "assign wq_mask_w0  = ~w0_m_q;"),
    ("tw_funnel_shift", TW, "<< {pk_r_q, 5'd0};", "<< {pk_r_q, 4'd0};"),
    ("tw_funnel_last", TW, "(pk_ph_q ? (tot == 5'd16) : (tot == 5'd8))", "(pk_ph_q ? (tot == 5'd16) : (tot == 5'd9))"),
    ("tw_funnel_noflush", TW, "if (last_px && (tot[2:0] != 3'd0) && (pk_ph_q || (tot < 5'd16))) pk_flush_q <= 1'b1;",
     "if (1'b0) pk_flush_q <= 1'b1;"),
    ("tw_funnel_acc_stale", TW, "if (job_go) pk_acc_q <= 256'd0;", "if (1'b0) pk_acc_q <= 256'd0;"),
    ("tw_head_bytelen", TW, "j_blen_q   <= {pxl_in, 2'b00};", "j_blen_q   <= {pxl_in, 2'b01};"),
    ("tw_shape_dropped", TW, "(px_chk == tw_pixels) && (tw_group <= 4'd10) &&", "(tw_group <= 4'd10) &&"),
    ("tw_shape_group", TW, "(px_chk == tw_pixels) && (tw_group <= 4'd10) &&", "(px_chk == tw_pixels) &&"),
    ("tw_shape_h", TW, "(tw_H != 16'd0) && (tw_W != 16'd0);", "(tw_W != 16'd0);"),
    ("tw_shape_w", TW, "(tw_H != 16'd0) && (tw_W != 16'd0);", "(tw_H != 16'd0);"),
    ("tw_shape_tw16", TW, "(tw_tw != 5'd0) && (tw_tw <= 5'd16) &&", "(tw_tw != 5'd0) &&"),
    ("tw_shape_th8", TW, "(tw_th != 4'd0) && (tw_th <= 4'd8) &&", "(tw_th != 4'd0) &&"),
    ("tw_shape_mask", TW, "wire        shape_ok = mask_ok &&", "wire        shape_ok = 1'b1 &&"),
    ("tw_stray_unchecked", TW, "wire         rsp_stray = rsp_valid && (!job_run || all_taken);", "wire         rsp_stray = 1'b0;"),
    ("tw_no_addr_wait", TW, "wire        copy_start = stg_pend_q && !fl_act_q && addr_rdy_q;", "wire        copy_start = stg_pend_q && !fl_act_q;"),
    ("tw_rsp_mask_unchecked", TW, "(rsp_lane_mask != j_mask_q) ||", "1'b0 ||"),
    ("tw_rsp_pixel_unchecked", TW, "(rsp_local_pixel != resp_q) ||", "1'b0 ||"),
    ("tw_rsp_target_unchecked", TW, "((rsp_target != {1'b0, j_region_q}) ||", "(1'b0 ||"),
    ("tw_rsp_format_unchecked", TW, "(rsp_format != {1'b0, j_fmt_q}));", "1'b0);"),
    ("tw_wrerr_ignored", TW, "wire ev_w0       = wr_err_w0 ||", "wire ev_w0       ="),
    ("tw_out_ok_open", TW, "wire         out_ok    = (!w0_v_q || wq_ready_w0) &&", "wire         out_ok    = 1'b1 &&"),
    ("tw_maxout_open", TW, "&& (w0_eff < MAX_OUT) && !fault_q;", "&& !fault_q;"),
    ("tw_hd_pop_unconditional", TW, "wire         hd_emit  = hd_act && rsp_valid && tb_free &&",
     "wire         hd_emit  = hd_act && rsp_valid &&"),
    ("tw_w0_timeout_late", TW, "({{(32-TOW){1'b0}}, w0_to_q} >= DMA_TIMEOUT));", "({{(32-TOW){1'b0}}, w0_to_q} >= DMA_TIMEOUT + 32'd300));"),
    ("tw_group_offset_hit", TW, "wire [6:0]   g12_in = {tw_group, 3'b000} + {1'b0, tw_group, 2'b00};",
     "wire [6:0]   g12_in = {tw_group, 3'b000};"),
    ("tw_hwfault_ignored", TW, "(ev_shape || ev_w0 || ev_rsp || hw_fault);", "(ev_shape || ev_w0 || ev_rsp);"),
    ("tw_progress_hw_dropped", TW, "assign progress   = progress_q | hw_progress;", "assign progress   = progress_q;"),
    ("tw_last_px_off", TW, "wire         last_px  = (resp_q + 8'd1 == j_pixels_q);", "wire         last_px  = (resp_q + 8'd2 == j_pixels_q);"),
    ("tw_no_pend_stall", TW, "!(stg_pend_q && !copy_start);", "1'b1;"),
    ("tw_rsp_code", TW, "ev_rsp ? 8'h0B", "ev_rsp ? 8'h0A"),
    ("tw_head_hw_swap", TW, ".head_h(j_h_q), .head_w(j_w_q),", ".head_h(j_w_q), .head_w(j_h_q),"),
    ("tw_head_tile_swap", TW, ".head_tile_y(j_ty_q), .head_tile_x(j_tx_q)", ".head_tile_y(j_tx_q), .head_tile_x(j_ty_q)"),
    ("tw_head_model", TW, ".head_model({6'd0, j_model_q})", ".head_model(8'd0)"),
    ("tw_head_flags", TW, ".head_flags({6'd0, j_hflags_q})", ".head_flags(8'd0)"),
    ("tw_head_frame", TW, ".head_frame_id(j_frame_q)", ".head_frame_id(16'd0)"),
    ("tw_head_group", TW, ".head_group({4'd0, j_group_q})", ".head_group(8'd0)"),
    ("tw_head_node", TW, ".head_node_id(j_node_q)", ".head_node_id(8'd0)"),
    ("tw_drain_region", TW, "assign drain_target         = {1'b0, j_region_q};", "assign drain_target         = 2'b00;"),
    ("tw_last_lane", TW, "({1'b0, fl_lane_q} + 5'd1 == {1'b0, j_live_q});", "({1'b0, fl_lane_q} + 5'd2 == {1'b0, j_live_q});"),
    ("tw_useful_head_x4", TW, "{7'd0, popcnt12(rsp_lane_mask), 2'b00}", "{9'd0, popcnt12(rsp_lane_mask)}"),
    ("hw_crc_init", HW, "crc_q <= 32'hFFFF_FFFF;", "crc_q <= 32'h0000_0000;"),
    ("hw_crc_final_xor", HW, "~crc_q,                                            // 28..31 crc32",
     "crc_q,                                             // 28..31 crc32"),
    ("hw_payload_offset", HW, "poff_q <= wr_q[RING_AW-1:0] + 32;", "poff_q <= wr_q[RING_AW-1:0] + 64;"),
    ("hw_head_no_wrap", HW, "wire [31:0] head_addr = ring_base + (wr_q & RING_MASK);",
     "wire [31:0] head_addr = ring_base + wr_q;"),
    ("hw_no_space_wait", HW, "wire        space_ok = (free_w >= {18'd0, need_q});", "wire        space_ok = 1'b1;"),
    ("hw_no_heartbeat", HW, "if (wait_q[5:0] == 6'd63) progress_q <= 1'b1;", "if (1'b0) progress_q <= 1'b1;"),
    ("hw_wd_limit_late", HW, "(wait_q >= wd_limit);", "(wait_q >= wd_limit + 32'd700);"),
    ("hw_over_ack", HW, "wire ack_ok = ack_valid && (ack_len <= used_w);", "wire ack_ok = ack_valid;"),
    ("hw_version", HW, "flags_q, DTYPE, model_q, 8'd2,", "flags_q, DTYPE, model_q, 8'd1,"),
    ("hw_group_node_swap", HW, "c_q, group_q, node_q,", "c_q, node_q, group_q,"),
    ("hw_pad_round", HW, "((len_in[4:0] != 5'd0) ? 13'd32 : 13'd0)", "13'd0"),
    ("hw_last_unchecked", HW, "wire ev_last    = pay_take && (tile_last != last_beat);", "wire ev_last    = 1'b0;"),
    ("hw_dma_timeout_late", HW, "{{(32-TOW){1'b0}}, to_q} >= DMA_TIMEOUT));", "{{(32-TOW){1'b0}}, to_q} >= DMA_TIMEOUT + 32'd300));"),
    ("hw_commit_len", HW, "assign commit_len   = {18'd0, need_q};", "assign commit_len   = {18'd0, pad_q};"),
    ("hw_commit_early", HW, "                        if (all_acked) begin\n                            state_q       <= H_IDLE;",
     "                        if (!wv_q) begin\n                            state_q       <= H_IDLE;"),
    ("hw_head_before_acks", HW, "if (all_acked && !crc_go_q) state_q <= H_HEAD;", "if (!crc_go_q) state_q <= H_HEAD;"),
    ("hw_byte_len_field", HW, "19'd0, blen_q,", "19'd0, pad_q,"),
    ("hw_free_off_by_one", HW, "wire [31:0] free_w = RING_SIZE - used_w;", "wire [31:0] free_w = RING_SIZE - used_w - 32'd1;"),
    ("hw_wrerr_ignored", HW, "wire ev_dma     = wr_err ||", "wire ev_dma     ="),
    ("hw_len_high_bits", HW, "wire        len_big  = (head_byte_len > MAX_PAYLOAD);",
     "wire        len_big  = (head_byte_len[12:0] > MAX_PAYLOAD[12:0]);"),
    ("hw_outcap_open", HW, "(out_eff < MAX_OUT) && !fault_q;", "!fault_q;"),
    ("hw_ack_no_wait_reset", HW, "else if (ack_valid) begin\n                            wait_q <= 32'd0;",
     "else if (ack_valid) begin\n                            wait_q <= wait_q + 32'd1;"),
    ("hw_heartbeat_128", HW, "if (wait_q[5:0] == 6'd63) progress_q <= 1'b1;", "if (wait_q[6:0] == 7'd127) progress_q <= 1'b1;"),
    ("hw_commit_addr", HW, "commit_addr_q <= head_addr;", "commit_addr_q <= head_addr + 32'd32;"),
    ("hw_used_saturate", HW, "wire [31:0] used_w = wr_q - rd_q;", "wire [31:0] used_w = (wr_q >= rd_q) ? (wr_q - rd_q) : 32'd0;"),
    ("tw_dr_no_reset", TW, "            dr_v_q     <= 1'b0;\n            resp_q     <= 8'd0;", "            resp_q     <= 8'd0;"),
    ("tw_w0v_no_reset", TW, "            w0_v_q     <= 1'b0;\n            w0_out_q   <= 6'd0;", "            w0_out_q   <= 6'd0;"),
    ("tw_w0out_no_reset", TW, "            w0_out_q   <= 6'd0;\n            w0_to_q    <= {TOW{1'b0}};", "            w0_to_q    <= {TOW{1'b0}};"),
]

TW_CASES = ["s8_n049_helmet_b2_pw", "s8_n075_ocr_b3_dw", "s8_n082_ocr_context_1x5", "rand_20261111_00",
            "rand_20261111_03", "rand_20261111_05", "rand_20261111_06", "rand_20261111_09",
            "head_n059_helmet_logits", "head_n071_plate_corners", "head_n083_ocr_ctc_head", "head_n039_coarse_vehicle_head"]
TW_EXTRA = [("rand_20261111_01", ["+INJ=mask"]), ("rand_20261111_01", ["+INJ=pixel"]), ("rand_20261111_01", ["+INJ=target"]),
            ("rand_20261111_01", ["+INJ=format"]), ("rand_20261111_01", ["+INJ=shape"]), ("rand_20261111_01", ["+INJ=shape2"]), ("rand_20261111_01", ["+INJ=shape3"]),
            ("rand_20261111_01", ["+INJ=shape4"]), ("rand_20261111_01", ["+INJ=shape5"]), ("rand_20261111_01", ["+INJ=shape6"]),
            ("rand_20261111_01", ["+INJ=shape7"]), ("rand_20261111_01", ["+INJ=stray"]),
            ("rand_20261111_01", ["+INJ=wrerr"]), ("rand_20261111_01", ["+INJ=nowdone"]),
            ("rand_20261111_01", ["+NEGCERT"]), ("s8_n049_helmet_b2_pw", ["+RDYPCT=100", "+ACKMIN=70", "+ACKMAX=90"]),
            ("rand_20261111_01", ["+RDYPCT=30", "+FILLPCT=100", "+POPPCT=100"]),
            ("rand_20261111_01", ["+RSTAT=17"]), ("rand_20261111_01", ["+RSTAT=100"]), ("head_n083_ocr_ctc_head", ["+RSTAT=40"]),
            ("head_n046_coarse_rider_head", ["+MODE=noack", "+WDLIMIT=1500"]),
            ("head_n046_coarse_rider_head", ["+MODE=late", "+WDLIMIT=1500", "+ACKDLY=0"]),
            ("head_n071_plate_corners", ["+RDYPCT=100", "+ACKMIN=70", "+ACKMAX=90", "+ACKDLY=0"])] + [
    ("pair_20261111_%02d_a" % k, ["+CASE2=pair_20261111_%02d_b" % k, "+CASE3=pair_20261111_%02d_c" % k]) for k in range(6)]


SNAP = None


def snapshot(out):
    """The package sources are copied once: a campaign never sees an edit made while it runs."""
    global SNAP
    SNAP = os.path.join(out, "snap")
    if os.path.isdir(SNAP):
        shutil.rmtree(SNAP)
    os.makedirs(os.path.join(SNAP, "tb"))
    for fn in (TW, HW):
        shutil.copy(os.path.join(RTLP, fn), os.path.join(SNAP, fn))
    for fn in ("tb_eits_p10_tensor_writer.v", "tb_eits_p10_head_writer.v"):
        shutil.copy(os.path.join(RTLP, "tb", fn), os.path.join(SNAP, "tb", fn))


def sh(cmd, cwd, log):
    with open(log, "w") as f:
        return subprocess.call(cmd, cwd=cwd, stdout=f, stderr=subprocess.STDOUT)


def build_tw(mdir, tbdir):
    """Verilator build of the tensor writer TB around the (mutated) RTL in mdir."""
    prim = os.path.join(tbdir, "prim_dpb_gsr.v")
    cmd = ["verilator", "--binary", "--timing", "-Wno-fatal", "-Wno-lint", "-Wno-style", "-Wno-WIDTH", "-Wno-UNOPTFLAT",
           "--top-module", "tb_eits_p10_tensor_writer", "-Mdir", os.path.join(mdir, "obj"), "-o", "tbw",
           "--x-assign", "unique", "--x-initial", "unique", "-CFLAGS", "-O0",
           os.path.join(SNAP, "tb", "tb_eits_p10_tensor_writer.v"), os.path.join(mdir, TW), os.path.join(mdir, HW),
           os.path.join(CANON, "eits_output_store.v"), os.path.join(CANON, "eits_output_store_core.v"), prim]
    return sh(cmd, mdir, os.path.join(mdir, "build.log")) == 0


def extract_prim(tbdir):
    """Verbatim copy of the vendor GSR and DPB modules (Verilator cannot take the whole prim_sim.v)."""
    src = open(os.path.join(GOWIN, "simlib", "gw5a", "prim_sim.v")).read()
    out = ""
    for name in ("GSR", "DPB"):
        m = re.search(r"^module\s+%s\s*[\(#;]" % name, src, re.M)
        out += src[m.start():src.index("endmodule", m.start()) + 9] + "\n"
    open(os.path.join(tbdir, "prim_dpb_gsr.v"), "w").write(out)


def run_tw(mdir, vecdir, case, extra):
    log = os.path.join(mdir, "run_%s_%s.log" % (case, "".join(x.strip("+=") for x in extra)[:30] or "std"))
    rc = sh([os.path.join(mdir, "obj", "tbw"), "+verilator+rand+reset+2", "+verilator+seed+17", "+VECDIR=" + vecdir,
             "+CASE=" + case] + extra, mdir, log)
    txt = open(log).read()
    ok = rc == 0 and "TB_P10_TENSOR_WRITER: PASS" in txt
    return ok


def run_hw_tb(mdir, vecdir):
    vvp = os.path.join(mdir, "hw.vvp")
    if sh(["iverilog", "-g2012", "-Wno-timescale", "-s", "tb_eits_p10_head_writer", "-o", vvp,
           os.path.join(SNAP, "tb", "tb_eits_p10_head_writer.v"), os.path.join(mdir, HW)], mdir, os.path.join(mdir, "hw_build.log")) != 0:
        return False
    log = os.path.join(mdir, "hw_run.log")
    rc = sh(["vvp", "-n", vvp, "+VECDIR=" + vecdir], mdir, log)
    return rc == 0 and "TB_P10_HEAD_WRITER: PASS" in open(log).read()


def one(args):
    name, f, old, new, out, vecdir, tbdir = args
    mdir = os.path.join(out, name)
    if os.path.isdir(mdir):
        shutil.rmtree(mdir)
    os.makedirs(mdir)
    for fn in (TW, HW):
        shutil.copy(os.path.join(SNAP, fn), os.path.join(mdir, fn))
    txt = open(os.path.join(mdir, f)).read()
    if name != "baseline":
        if txt.count(old) != 1:
            return name, "ERROR", "pattern occurs %d times" % txt.count(old)
        open(os.path.join(mdir, f), "w").write(txt.replace(old, new))
    killer = None
    if (f == HW or name == "baseline") and run_hw_tb(mdir, vecdir) is False:
        killer = "tb_eits_p10_head_writer"
    if killer is None or name == "baseline":
        if not build_tw(mdir, tbdir):
            return name, "ERROR", "mutated RTL does not build (see %s/build.log)" % mdir
        runs = [(c, []) for c in TW_CASES] + TW_EXTRA
        if f == HW:
            runs = [r for r in runs if r[0].startswith("head_")]
        for case, extra in runs:
            if not run_tw(mdir, vecdir, case, extra):
                if killer is None:
                    killer = "%s %s" % (case, " ".join(extra))
                if name != "baseline":
                    break
    if name == "baseline":
        return name, ("FAILED" if killer else "PASSED"), (("first failing run: " + killer) if killer else
                                                           "head TB + %d tensor writer runs pass on the unmutated RTL" % (len(TW_CASES) + len(TW_EXTRA)))
    return name, ("KILLED" if killer else "SURVIVED"), killer or ""


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--out")
    ap.add_argument("--vecdir")
    ap.add_argument("--only")
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--jobs", type=int, default=2)
    a = ap.parse_args()
    if a.list:
        for m in MUT:
            print("%-26s %s" % (m[0], m[1]))
        return 0
    if not a.out or not a.vecdir:
        ap.error("--out and --vecdir are required")
    os.makedirs(a.out, exist_ok=True)
    extract_prim(a.out)
    snapshot(a.out)
    sel = [m for m in MUT if not a.only or m[0] in a.only.split(",")]
    want_base = (not a.only) or ("baseline" in a.only.split(","))
    jobs = [(m[0], m[1], m[2], m[3], a.out, os.path.abspath(a.vecdir), a.out) for m in sel]
    if want_base:
        jobs.insert(0, ("baseline", TW, "", "", a.out, os.path.abspath(a.vecdir), a.out))
    bad = 0
    nmut = 0
    killed = 0
    with concurrent.futures.ThreadPoolExecutor(max_workers=a.jobs) as ex:
        for name, verdict, info in ex.map(one, jobs):
            if name == "baseline":
                print("BASELINE %-25s %-8s %s" % (name, verdict, info), flush=True)
                if verdict != "PASSED":
                    bad += 1
                continue
            nmut += 1
            print("MUTANT %-26s %-8s %s" % (name, verdict, info), flush=True)
            if verdict == "KILLED":
                killed += 1
            else:
                bad += 1
    print("MUTANTS: %d of %d killed" % (killed, nmut))
    return 1 if bad else 0


if __name__ == "__main__":
    sys.exit(main())
