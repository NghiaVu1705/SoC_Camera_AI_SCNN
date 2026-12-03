#!/usr/bin/env python3
"""fw2v_mutate.py - mutation run of the independent FW2 suite (and of the author's tests, for comparison).

For every mutant of a firmware source of lane FW2 the script makes a private copy of firmware/target/ae350_smoke/{src,bsp},
applies one textual mutation, and runs
  (1) the independent suite of this directory (run_fw2_tests.sh --fw <copy> --only <suite>) and
  (2) the lane author's own host test of that module, built exactly like tests/fw2.mk builds it, against the copy.
A mutant is KILLED by a test when the build or run fails, the program crashes / times out, or the number of errors in its
verdict line exceeds the number of the unmutated run (the suite reports confirmed findings of the lane as errors, so the
unmutated baseline of a suite may be non-zero).  Survivors are weaknesses of the tests (or equivalent mutants).

usage: fw2v_mutate.py --workdir DIR --data DIR [--jobs N] [--only id,id] [--skip-author]
Nothing is written into the package.
"""
import argparse
import concurrent.futures
import os
import re
import shutil
import subprocess
import sys
import time

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.realpath(__file__))
FPGA = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
FW_REAL = os.path.join(FPGA, "firmware", "target", "ae350_smoke")
FW_ALIAS = "/tmp/eits_pkg/SoC_Camera_AI_FPGA/firmware/target/ae350_smoke"      # space-free path of the same directory
TESTS = os.path.join(FW_ALIAS, "tests")
ORACLE_DIR = os.path.join("/tmp/eits_pkg/SoC_Camera_AI_FPGA/Verification/oracle")

# id, suite of the independent runner, source file, old text, new text, description
M = []


def mut(mid, suite, src, old, new, desc):
    M.append(dict(id=mid, suite=suite, src=src, old=old, new=new, desc=desc))


# ---- jobs ------------------------------------------------------------------------------------------------------
mut("J1", "jobs", "eits_p10_jobs.c", "    if (ctx->next_code == 0u)           /* a submit of 0", "    if (0)           /* a submit of 0",
    "no skip of the code 0 when the 32-bit submit code wraps")
mut("J2", "jobs", "eits_p10_jobs.c", "    eits_wr(EITS_P10_ENG_WPARAM_BASE, regs.wparam_base);\n", "", "WPARAM_BASE is not written")
mut("J3", "jobs", "eits_p10_jobs.c", "if (res->wrow_base != regs.wrow_base || res->wparam_base", "if (res->wparam_base",
    "WROW_BASE readback not compared")
mut("J4", "jobs", "eits_p10_jobs.c", "} else if (res->done_id != res->job_code) {", "} else if (0) {", "JOB_DONE_ID not compared with the code")
mut("J5", "jobs", "eits_p10_jobs.c", "} else if (res->nodes_done != prog->models[model].node_count) {", "} else if (0) {",
    "the chain on the scoreboard is not checked after DONE")
mut("J6", "jobs", "eits_p10_jobs.c", "    res->reset_rc = eits_p10_engine_soft_reset();", "    res->reset_rc = EITS_OK;",
    "no SOFT_RESET after a fault or time-out")
mut("J7", "jobs", "eits_p10_jobs.c", "    if (!eits_p10_status_ready(st)) {", "    if (0) {", "a latched FAULT / ENABLE = 0 is not repaired before the submit")
mut("J8", "jobs", "eits_p10_jobs.c", "    if ((st & EITS_ENG_STATUS_BUSY) != 0u) {", "    if (0) {", "a busy engine is not detected")
mut("J9", "jobs", "eits_p10_jobs.c", "    ctx->timeouts++;", "    ;", "time-outs not counted")
mut("J10", "jobs", "eits_p10_jobs.c", "eits_wait_done(&w, timeout_cycles, 1)", "eits_wait_done(&w, timeout_cycles, 0)",
    "STATUS.DONE (sticky) accepted as the end of the job as well as the IRQ latch")
mut("J11", "jobs", "eits_p10_jobs.c", "    eits_wr(EITS_ENG_JOB_DESC, regs.job_desc);\n", "    eits_wr(EITS_ENG_JOB_DESC, regs.job_desc & ~0xFFFF0000u);\n",
    "FRAME_ID dropped from JOB_DESC")
# ---- preprocess ---------------------------------------------------------------------------------------------------
mut("P1", "pre", "eits_p10_pre.c", "fx = (crop_w * 256u + dst_w - 1u) / dst_w;", "fx = (crop_w * 256u) / dst_w;", "fit scale rounds down instead of up (X)")
mut("P2", "pre", "eits_p10_pre.c", "    if ((n % d) != 0 && n < 0)\n        q--;", "    if (0)\n        q--;", "round_div truncates for negative values")
mut("P3", "pre", "eits_p10_pre.c", "uint32_t cw = ((uint32_t)cfg->crop_w * 256u + sx / 2u) / sx;", "uint32_t cw = ((uint32_t)cfg->crop_w * 256u + sx / 4u) / sx;",
    "content width rounds differently")
mut("P4", "pre", "eits_p10_pre.c", "if (u128_cmp(u128_add(num, num), den) >= 0)", "if (u128_cmp(u128_add(num, num), den) > 0)", "homography: exact halves round toward zero")
mut("P5", "pre", "eits_p10_pre.c", "if ((c->src & 31u) != 0u || (c->dst & 31u) != 0u || (c->dst_w & 31u) != 0u)", "if ((c->dst & 31u) != 0u || (c->dst_w & 31u) != 0u)",
    "PRE_SRC alignment not checked")
mut("P6", "pre", "eits_p10_pre.c", "    pre_wr(EITS_P10_PRE_DONE, EITS_P10_PRE_DONE_DONE);                      /* clear the DONE / ERROR / fault latches of an earlier run */\n", "",
    "stale DONE / ERROR not cleared before START")
mut("P7", "pre", "eits_p10_pre.c", "(cfg->dst_arena ? EITS_P10_PRE_CTRL_DST_ARENA : 0u)", "0u", "DST_ARENA bit never written")
mut("P8", "pre", "eits_p10_pre.c", "if (x1 > (int32_t)FRAME_W) {", "if (x1 > (int32_t)FRAME_W + 1) {", "box clamped one pixel too late on the right")
mut("P9", "pre", "eits_p10_pre.c", "if ((D + G) * sd <= 0 || (D + Hh) * sd <= 0 || (D + G + Hh) * sd <= 0)", "if ((D + G) * sd <= 0 || (D + Hh) * sd <= 0)",
    "homography denominator not checked at the fourth corner")
mut("P10", "pre", "eits_p10_pre.c", "if ((pre_rd(EITS_P10_PRE_DONE) & EITS_P10_PRE_DONE_BUSY) != 0u) {", "if (0) {", "a busy PRE block is not detected")
mut("P11", "pre", "eits_p10_pre.c", "    return (int32_t)cfg->crop_x + round_div((mx - (int32_t)left) * (int32_t)cfg->scale_x_q8, 256);",
    "    return (int32_t)cfg->crop_x + (((mx - (int32_t)left) * (int32_t)cfg->scale_x_q8) >> 8);", "model->source maps with floor instead of round")
# ---- camera ring ----------------------------------------------------------------------------------------------------
mut("C1", "camera", "eits_p10_camring.c", "uint32_t n = (target - rd) & mask;", "uint32_t n = (target - rd);", "ACK length without the ring mask (wrap)")
mut("C2", "camera", "eits_p10_camring.c", "(st & EITS_P10_CAMR_STATUS_FRAME_EOF) != 0u && (st & EITS_P10_CAMR_STATUS_FIFO_EMPTY) != 0u", "(st & EITS_P10_CAMR_STATUS_FRAME_EOF) != 0u",
    "a frame is complete at EOF, before its beats left the FIFO")
mut("C3", "camera", "eits_p10_camring.c", "        if (s1 == s2) {", "        if (1) {", "seqlock without the second sequence read")
mut("C4", "camera", "eits_p10_camring.c", "newest = r->q[r->q_n - 1u];", "newest = r->q[0];", "acquire hands out the oldest frame")
mut("C5", "camera", "eits_p10_camring.c", "    target = r->q_n > 1u ? off_of(r, r->q[1].base) : (off_of(r, r->q[0].base) + r->frame_bytes) & ring_mask(r);",
    "    target = (off_of(r, r->q[0].base) + r->frame_bytes) & ring_mask(r);", "release stops at the end of the frame, a gap in front of the next frame is left")
mut("C6", "camera", "eits_p10_camring.c", "    uint32_t target;\n\n    if (r->held)\n        return EITS_P10_CAM_OK;\n    if (r->q_n != 0u)", "    uint32_t target;\n\n    return EITS_P10_CAM_OK;\n    if (r->q_n != 0u)",
    "trim is a no-op: frames that are never used are never released")
mut("C7", "camera", "eits_p10_camring.c", "    cr_wr(EITS_P10_CAMR_STATUS, EITS_P10_CAMR_STATUS_OVERFLOW);        /* clear a flag left by an earlier run */\n", "",
    "init does not clear a stale OVERFLOW")
mut("C8", "camera", "eits_p10_camring.c", "        r->overflow_events++;", "        ;", "OVERFLOW events not counted")
mut("C9", "camera", "eits_p10_camring.c", "    return (uint64_t)off_of(r, base) + r->frame_bytes <= r->ring_bytes;", "    return 1;", "frames across the end of the ring are handed out")
mut("C10", "camera", "eits_p10_camring.c", "    if (n > used)                       /* more than the ring holds", "    if (0)                       /* more than the ring holds",
    "no check of the ACK length against the bytes in use")
mut("C11", "camera", "eits_p10_camring.c", "            if (r->cur_valid && !r->cur_queued) {\n                q_push(r, &r->cur);\n                fresh++;\n            }",
    "            if (0) {\n                q_push(r, &r->cur);\n                fresh++;\n            }", "a frame is complete only through its own EOF (not when the next one starts)")
# ---- spool ------------------------------------------------------------------------------------------------------------
mut("S1", "spool", "eits_spool.c", "        } else if (rec <= s->tail) {", "        } else if (rec < s->tail) {", "off-by-one: a record that exactly fills the free bytes in front of the tail is refused")
mut("S2", "spool", "eits_spool.c", "        s->tail = 0u;\n        s->wrap_end = 0u;\n    }\n}", "        s->tail = 0u;\n    }\n}", "the gap marker survives the skip")
mut("S3", "spool", "eits_spool.c", "    if (crc != want)\n        return -4;", "    if (0)\n        return -4;", "record CRC-32 not verified")
mut("S4", "spool", "eits_spool.c", "        skip_gap(s);                    /* the last record in front of the gap: continue at the base */\n", "",
    "ACK across the gap does not move the tail to the base (the lane F defect)")
mut("S5", "spool", "eits_spool.c", "    if (s->used + rec > s->bytes) {\n        s->drops++;\n        return -2;\n    }", "    if (s->used + rec > s->bytes + 1u) {\n        s->drops++;\n        return -2;\n    }",
    "capacity check off by one")
mut("S6", "spool", "eits_spool.c", "    if (len > capacity || t0 + rec > s->bytes)\n        return -3;", "    if (t0 + rec > s->bytes)\n        return -3;", "read ignores the capacity of the caller's buffer")
# ---- traffic ----------------------------------------------------------------------------------------------------------
mut("T1", "traffic", "eits_traffic.c", "    tr_wr(EITS_P10_TRAF_CTRL, en | EITS_P10_TRAF_CTRL_FAULT_CLEAR);", "    tr_wr(EITS_P10_TRAF_CTRL, EITS_P10_TRAF_CTRL_FAULT_CLEAR);",
    "fault_clear switches the controller off")
mut("T2", "traffic", "eits_traffic.c", "    return hw->lamp_ns == EITS_LAMP_RED || hw->lamp_ew == EITS_LAMP_RED;", "    return 1;", "two non-red heads read as safe")
mut("T3", "traffic", "eits_traffic.c", "cfg->green_ns_ms > EITS_TRAFFIC_GREEN_MAX_MS)", "cfg->green_ns_ms >= EITS_TRAFFIC_GREEN_MAX_MS)", "green 30 s refused")
mut("T4", "traffic", "eits_traffic.c", "        if (phase == EITS_TRAFFIC_EW)\n            v |= EITS_P10_TRAF_DEMAND_PHASE;", "        if (phase == EITS_TRAFFIC_NS)\n            v |= EITS_P10_TRAF_DEMAND_PHASE;", "demand phase inverted")
mut("T5", "traffic", "eits_traffic.c", "if (code > (uint32_t)EITS_TRAFFIC_FAULT) {", "if (code > 9u) {", "state code 9 accepted")
mut("T6", "traffic", "eits_traffic.c", "    if (cfg->green_ns_ms != cfg->green_ew_ms)\n        return -3;\n    tr_wr", "    tr_wr", "different green durations accepted for the single green register")
# ---- boot ---------------------------------------------------------------------------------------------------------------
mut("B1", "boot", "eits_p10_boot.c", "uint32_t k = EITS_P10_BOOT_PREFIX_BYTES - off;", "uint32_t k = EITS_P10_BOOT_PREFIX_BYTES - off + 1u;", "off by one at the 3200 byte boundary of the program stream")
mut("B2", "boot", "eits_p10_boot.c", "        ack(b, io, stream, b->next_off[stream]);\n        return;\n    }\n    if (off > b->next_off[stream]) {",
    "        ack(b, io, stream, b->next_off[stream]);\n    }\n    if (off > b->next_off[stream]) {", "a repeated frame is stored again")
mut("B3", "boot", "eits_p10_boot.c", "    if (memcmp(d, b->program_sha, 32) != 0)\n        return EITS_P10_BOOT_E_SHA;", "    if (0)\n        return EITS_P10_BOOT_E_SHA;", "the START digest of the program stream is not checked")
mut("B4", "boot", "eits_p10_boot.c", "eits_crc32(h, 0x1F8u) != rd32(h + 0x1F8)", "0", "record header CRC-32 not checked")
mut("B5", "boot", "eits_p10_boot.c", "raw[0] != (uint8_t)eits_p10_descriptor_checksum(raw)", "0", "descriptor CRC-8 not checked")
mut("B6", "boot", "eits_p10_boot.c", "    if (b->next_off[0] != b->program_bytes || b->next_off[1] != b->record_bytes) {", "    if (0) {", "END accepted before both streams are complete")
mut("B7", "boot", "eits_p10_boot.c", "        if (n < cap)\n            buf[n++] = c;", "        if (n <= cap)\n            buf[n++] = c;", "frame buffer overflow by one byte")
mut("B8", "boot", "eits_p10_boot.c", "    eits_wr(EITS_P10_ENG_PROG_COUNT, EITS_P10_PROG_COUNT);\n", "", "PROG_COUNT not written")
mut("B9", "boot", "eits_p10_boot.c", "rb > EITS_P10_BOOT_RECORD_CAPACITY) {\n        nak(b, io, EITS_P10_BOOT_NAK_SIZE", "rb > 0xFFFFFFFFu) {\n        nak(b, io, EITS_P10_BOOT_NAK_SIZE", "no upper limit of the record stream size")
mut("B10", "boot", "eits_p10_boot.c", "    eits_p10_ddr_write(ddr_ptr(EITS_P10_STAGE_DESC_ADDR), b->program.sec[EITS_P10_SEC_DESC], b->program.sec_bytes[EITS_P10_SEC_DESC]);\n", "",
    "the DESC copy of the CPU window is not written")
mut("B11", "boot", "eits_p10_boot.c", "m->wrow_base = m->weight_offset / EITS_P10_WEIGHT_ROW_BYTES;", "m->wrow_base = m->weight_offset / 128u;", "WROW_BASE derived with the wrong row size")
mut("B12", "boot", "eits_p10_boot.c", "    nak(b, io, EITS_P10_BOOT_NAK_GAP, stream, b->next_off[stream]);", "    nak(b, io, EITS_P10_BOOT_NAK_GAP, stream, off);",
    "the NAK of a gap names the received offset instead of the expected one")
mut("B13", "boot", "eits_p10_boot.c", "    if (off > b->next_off[stream]) {            /* a frame was lost */\n        b->frames_gap++;\n        nak(b, io, EITS_P10_BOOT_NAK_GAP, stream, b->next_off[stream]);\n        return;\n    }",
    "    if (0) {\n        return;\n    }", "a frame above the cursor is stored (gap not detected)")
mut("B14", "boot", "eits_p10_boot.c", "        b->started = 0u;                        /* the host has to START again */", "        ;", "after a failed verification the receiver keeps taking data")
mut("B15", "boot", "eits_p10_boot.c", "            if (i == EITS_P10_SEC_WEIGHTS && memcmp(d, p->weights_sha, 32) != 0)\n                return EITS_P10_BOOT_E_SHA;", "",
    "the weights digest of the header is not compared")

# ---- author tests ---------------------------------------------------------------------------------------------------------
MOCK = ["tests/mock_p10_top.c", "src/eits_engine.c", "src/eits_hostload.c", "src/eits_program.c", "src/eits_sha256.c", "src/eits_crc.c", "src/eits_p10_mem.c",
        "src/eits_head.c"]
AUTHOR = {
    "spool": dict(srcs=["tests/host_fw2_spool_check.c", "src/eits_spool.c", "src/eits_crc.c", "src/eits_p10_mem.c"], args=[]),
    "jobs": dict(srcs=["tests/host_fw2_jobs_check.c", "src/eits_p10_jobs.c", "src/eits_irq.c"] + MOCK, args=["@program"]),
    "pre": dict(srcs=["tests/host_fw2_pre_check.c", "tests/fw2_pre_model.c", "src/eits_p10_pre.c"] + MOCK, args=["@preout"]),
    "camera": dict(srcs=["tests/host_fw2_camring_check.c", "tests/fw2_camring_model.c", "src/eits_p10_camring.c"] + MOCK, args=[]),
    "traffic": dict(srcs=["tests/host_fw2_traffic_check.c", "tests/fw2_traffic_model.c", "src/eits_traffic.c", "src/eits_time.c"] + MOCK, args=[]),
    "boot": dict(srcs=["tests/host_fw2_boot_check.c", "tests/p10_mem_interpose.c", "src/eits_p10_boot.c", "src/eits_p10_jobs.c", "src/eits_cobs.c", "src/eits_time.c"] + MOCK,
                 args=["@program", "@records"], extra=["-fno-builtin", "-D_FORTIFY_SOURCE=0"]),
}


def run(cmd, timeout, cwd=None, env=None):
    t0 = time.time()
    try:
        p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=timeout, cwd=cwd, env=env)
        return p.returncode, p.stdout.decode("utf-8", "replace"), time.time() - t0
    except subprocess.TimeoutExpired as e:
        return 124, (e.stdout or b"").decode("utf-8", "replace") + "\n<timeout>", time.time() - t0


def verdict_errors(text):
    m = re.findall(r"FW2V-[A-Z]+: (PASS|FAIL) checks=\d+ errors=(\d+)", text)
    if m:
        return int(m[-1][1])
    return None


def apply_mutation(srcdir, m):
    path = os.path.join(srcdir, m["src"])
    s = open(path).read()
    n = s.count(m["old"])
    if n != 1:
        return "invalid: pattern found %d times" % n
    open(path, "w").write(s.replace(m["old"], m["new"]))
    return None


def do_mutant(m, args, baseline):
    wd = os.path.join(args.workdir, m["id"])
    shutil.rmtree(wd, ignore_errors=True)
    os.makedirs(wd)
    fw = os.path.join(wd, "fw")
    os.makedirs(fw)
    shutil.copytree(os.path.join(FW_REAL, "src"), os.path.join(fw, "src"))
    shutil.copytree(os.path.join(FW_REAL, "bsp"), os.path.join(fw, "bsp"))
    res = dict(id=m["id"], desc=m["desc"], suite=m["suite"])
    err = apply_mutation(os.path.join(fw, "src"), m)
    if err:
        res.update(status="INVALID", mine="-", author="-", note=err)
        return res
    # (1) the independent suite
    cmd = [os.path.join(HERE, "run_fw2_tests.sh"), os.path.join(wd, "out"), "--data", args.data, "--fw", fw, "--only", m["suite"]]
    env = dict(os.environ, FW2V_TIMEOUT="400", FW2V_PRINT_LIMIT="5")
    rc, text, dt = run(cmd, 900, env=env)
    base = baseline.get(m["suite"], 0)
    errs = verdict_errors(text)
    if "FAIL compiling" in text or "FW2V-WARN" in text and False:
        mine = "KILLED(build)"
    elif errs is None:
        mine = "KILLED(crash/timeout)" if rc != 0 or "<timeout>" in text else "?"
    elif errs > base:
        mine = "KILLED(%d>%d)" % (errs, base)
    else:
        mine = "SURVIVED"
    res["mine"] = mine
    res["mine_time"] = dt
    open(os.path.join(wd, "mine.log"), "w").write(text)
    # (2) the author's test of the module
    if args.skip_author:
        res["author"] = "-"
    else:
        a = AUTHOR[m["suite"]]
        exe = os.path.join(wd, "author_test")
        flags = ["-std=c11", "-O1", "-g", "-Wall", "-Wextra", "-Wshadow", "-Wconversion", "-DHOST_TEST", "-I" + os.path.join(fw, "src"), "-I" + os.path.join(fw, "bsp"),
                 "-fsanitize=undefined,address", "-fno-sanitize-recover=undefined"] + a.get("extra", [])
        srcs = []
        for s in a["srcs"]:
            if s.startswith("tests/"):
                srcs.append(os.path.join(TESTS, s[len("tests/"):]))
            else:
                srcs.append(os.path.join(fw, s))
        rc1, text1, dt1 = run([os.environ.get("CC", "cc")] + flags + srcs + ["-o", exe], 900)
        if rc1 != 0:
            res["author"] = "KILLED(build)"
        else:
            runargs = []
            for x in a["args"]:
                if x == "@program":
                    runargs.append(os.path.join(args.data, "program.bundle"))
                elif x == "@records":
                    runargs.append(os.path.join(args.data, "records.bundle"))
                elif x == "@preout":
                    os.makedirs(os.path.join(wd, "pre_out"), exist_ok=True)
                    runargs.append(os.path.join(wd, "pre_out"))
                else:
                    runargs.append(x)
            rc2, text2, dt2 = run([exe] + runargs, 900)
            text = text1 + text2
            if rc2 == 0 and m["suite"] == "pre":
                rc3, text3, dt3 = run([sys.executable, "-B", os.path.join(FW_ALIAS, "tools", "fw2_pre_ref.py"), "--dir", os.path.join(wd, "pre_out"), "--oracle-dir", ORACLE_DIR], 600)
                rc2, text = rc3, text + text3
            res["author"] = "SURVIVED" if rc2 == 0 else ("KILLED(timeout)" if rc2 == 124 else "KILLED(rc=%d)" % rc2)
            open(os.path.join(wd, "author.log"), "w").write(text)
    res["status"] = "ok"
    return res


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--workdir", required=True)
    ap.add_argument("--data", required=True)
    ap.add_argument("--jobs", type=int, default=4)
    ap.add_argument("--only", default="")
    ap.add_argument("--skip-author", action="store_true")
    ap.add_argument("--list", action="store_true")
    args = ap.parse_args()
    if args.list:
        for m in M:
            print(m["id"], m["suite"], m["src"], m["desc"])
        return 0
    os.makedirs(args.workdir, exist_ok=True)
    sel = [m for m in M if not args.only or m["id"] in args.only.split(",")]
    # baselines of the unmutated sources
    baseline = {}
    for suite in sorted(set(m["suite"] for m in sel)):
        rc, text, dt = run([os.path.join(HERE, "run_fw2_tests.sh"), os.path.join(args.workdir, "baseline"), "--data", args.data, "--only", suite], 900,
                           env=dict(os.environ, FW2V_PRINT_LIMIT="1"))
        e = verdict_errors(text)
        baseline[suite] = e if e is not None else 0
        print("baseline %-8s errors=%s (%.0fs)" % (suite, e, dt), flush=True)
    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=args.jobs) as ex:
        futs = {ex.submit(do_mutant, m, args, baseline): m for m in sel}
        for f in concurrent.futures.as_completed(futs):
            r = f.result()
            results.append(r)
            print("%-4s %-8s mine=%-22s author=%-22s %s" % (r["id"], r["suite"], r.get("mine"), r.get("author"), r["desc"]), flush=True)
    results.sort(key=lambda r: [x for x in M if x["id"] == r["id"]] and M.index([x for x in M if x["id"] == r["id"]][0]))
    n = len(results)
    inv = sum(1 for r in results if r["status"] == "INVALID")
    mine_k = sum(1 for r in results if str(r.get("mine")).startswith("KILLED"))
    auth_k = sum(1 for r in results if str(r.get("author")).startswith("KILLED"))
    print("\nFW2V-MUTATION: mutants=%d invalid=%d  independent suite killed %d, author tests killed %d" % (n, inv, mine_k, auth_k))
    for r in results:
        if r["status"] == "ok" and (r.get("mine") == "SURVIVED" or r.get("author") == "SURVIVED"):
            print("  survivor %-4s [mine=%s author=%s] %s: %s" % (r["id"], r.get("mine"), r.get("author"), r["suite"], r["desc"]))
    return 0 if inv == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
