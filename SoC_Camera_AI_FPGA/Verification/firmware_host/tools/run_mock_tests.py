#!/usr/bin/env python3
"""run_mock_tests.py - drive tests/mock_hw.c (the firmware flow against a software
model of ENGINE / SYS / UART2 and, for the V1 builds, the CAM front-end) and check the UART log.

V0 suite (--exe): the whole flow must PASS with zero illegal bus accesses and without ever
touching the CAM slot. Then the model is made to misbehave and the firmware must notice and say so:
  * a corrupted RESULT field (every kind of field, ACC / RQ8 / SCALED32 / the
    three error-flag groups / reserved bits / reserved words / swapped pixels) ->
    exactly that job FAILs and the first mismatches are printed in detail;
  * a hang, a spurious fault, a wrong JOB_DONE_ID, a missing IRQ latch -> clean
    FAIL lines, recovery by SOFT_RESET, no endless loop, abort after 3 in a row;
  * alternative (equally legal) hardware behaviours -> still PASS: SOFT_RESET also
    clearing CTRL.ENABLE, SOFT_RESET leaving IRQ_STATUS alone, a stale STATUS.DONE
    that lingers after the submit, a late neural PLL lock, 25/50 MHz clk_neural;
  * typing 'r' on the UART re-runs the test; the summary repeats every 10 HB.

V1 suite (--exe-v1 / --exe-v1-dump, built with -DEITS_V1_CAMERA=1 [-DEITS_CAM_DUMP=1]): the same
V0 flow plus the camera section. Every number the firmware prints about the synthetic scene (CAP_SUM,
gray statistics, the 22 ASCII rows, the 12 filter outputs of the first window, the PGM bytes) is compared
with tools/cam_model.py, an independent Python model. Failure scenarios: late sensor (still PASS),
sensor never comes up (NACK / stuck sequencer / no PCLK), wrong CAM.ID, bitstream without the camera,
capture that never finishes, ARM ignored (also a stale CAP_DONE), a corrupted buffer word
(CAM-SUM: FAIL), a corrupted camera engine job.
"""
import sys
sys.dont_write_bytecode = True

import argparse
import os
import re
import subprocess

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import cam_model as cm          # noqa: E402
import cam_pgm_extract as ce    # noqa: E402
import gen_vectors as gv        # noqa: E402  (load_oracle)


def run(exe, args):
    p = subprocess.run([exe] + args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=300)
    raw = p.stdout
    text = raw.decode("latin-1").replace("\r", "")
    return p.returncode, text.splitlines(), p.stderr.decode("latin-1"), raw


class Case:
    def __init__(self, name, args, must=(), must_not=(), job_fail=None, buserr_ok=False, exe="v0", extra=()):
        self.name = name
        self.args = args
        self.must = list(must)
        self.must_not = list(must_not)
        self.job_fail = job_fail              # set of job numbers that must FAIL (table jobs only)
        self.buserr_ok = buserr_ok
        self.exe = exe                        # "v0", "v1" or "v1d" (V1 with the PGM dump)
        self.extra = list(extra)              # callables (lines, raw) -> list of problem strings


ALL_PASS_MUST = [
    r"^EITS-SMOKE V0$",
    r"^UART: uclk=50000000 baud=115200 osc=14 div=31 actual=115207 err_ppm=64$",
    r"^SYS-TEST: PASS$",
    r"^SCRATCH: PASS pairs=74 errors=0",
    r"^LED: PASS .*saved=0x012 restored=0x012",
    r"^ENGINE-ID: PASS$",
    r"^WINDOWS: PASS errors=0",
    r"^RESULT: PASS \(jobs=\d+, lanes=\d+\)$",
    r"^JOB 1-recheck: PASS ",
    r"^FAULT: injected .*cause=0x03 source=1 slot=5 kind=0 ",
    r"^FAULT-TEST: PASS$",
    r"^SMOKE: PASS \(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS\)$",
    r"^HB 1$",
    r"^MOCK: bus_errors=0 res_reads_beyond_npix=0 .*uart_init=OK uart_baud=115207 ",
]
NO_FAIL = [r"FAIL", r"MISMATCH", r"^TRAP", r"WARN", r"^NOTE", r"ABORT"]

# V0 flow inside a V1 build: the same lines, but the summary carries cam=...
V1_V0_MUST = [m for m in ALL_PASS_MUST if not m.startswith(r"^SMOKE: PASS")] + [
    r"^FW: ae350_smoke V0 jobs=\d+ .* camera=v1-lite cam_dump=[01] cam_cfg_timeout_ms=3000$",
    r"cam_ctrl_bad=0 cam_buf_early=0 ",
]


def mismatch(job, pix, lane, field):
    return r"^MISMATCH job=%d pix=%d lane=%s field=%s " % (job, pix, lane, field)


def build_cases():
    cases = [
        Case("baseline", ["--hb", "3"],
             ALL_PASS_MUST + [r"^HB 2$", r"^HB 3$", r"cam_accesses=0 cam_ctrl_bad=0 cam_buf_early=0 cam_arms=0$"],
             NO_FAIL + [r"^CAM"], job_fail=set()),
        Case("neural clock 50 MHz", ["--neural-mhz", "50"], ALL_PASS_MUST + [r"clk_neural=50MHz", r"^CLK-MEAS: OK .*neural=50MHz"],
             NO_FAIL, job_fail=set()),
        Case("neural clock 25 MHz", ["--neural-mhz", "25"], ALL_PASS_MUST + [r"clk_neural=25MHz", r"^CLK-MEAS: OK .*neural=25MHz"],
             NO_FAIL, job_fail=set()),
        Case("SOFT_RESET also clears CTRL.ENABLE", ["--reset-clears-enable"], ALL_PASS_MUST, NO_FAIL, job_fail=set()),
        Case("SOFT_RESET leaves IRQ_STATUS alone", ["--reset-keeps-irq"], ALL_PASS_MUST, NO_FAIL, job_fail=set()),
        Case("stale STATUS.DONE lingers after the submit", ["--sticky-done"], ALL_PASS_MUST, NO_FAIL, job_fail=set()),
        Case("all alternative reset/DONE semantics together",
             ["--sticky-done", "--reset-keeps-irq", "--reset-clears-enable"], ALL_PASS_MUST, NO_FAIL, job_fail=set()),
        Case("neural PLL locks late", ["--pll-late", "40"], ALL_PASS_MUST + [r"pll_neural=1"], NO_FAIL, job_fail=set()),
        Case("summary repeats every 10 HB", ["--hb", "11"],
             ALL_PASS_MUST + [r"^HB 10$", r"^SMOKE-AGAIN: PASS ", r"^HB 11$"], NO_FAIL, job_fail=set()),
        Case("'r' on the UART re-runs the test", ["--rx", "r", "--hb", "3"],
             ALL_PASS_MUST + [r"^SMOKE-RERUN: run=2$"], NO_FAIL, job_fail=set()),
        Case("V0 firmware on a bitstream that has the camera never touches the CAM slot", ["--cam"],
             ALL_PASS_MUST + [r"cam_accesses=0 cam_ctrl_bad=0 cam_buf_early=0 cam_arms=0$", r"camera_f=1"],
             NO_FAIL + [r"^CAM"], job_fail=set()),
    ]

    # corrupted RESULT fields: (kind, job, pix, lane, field shown in the MISMATCH line)
    inj = [
        ("acc",     1, 3, 5,  "ACC"),
        ("rq8",     4, 2, 7,  "RQ8"),
        ("sc32",    5, 1, 3,  "SC32"),
        ("macerr",  3, 0, 0,  "MACERR"),
        ("rqerr",   3, 6, 2,  "RQERR"),
        ("s32err",  2, 5, 11, "S32ERR"),
        ("fa_rsvd", 4, 0, 0,  "FLAGA_RSVD"),
        ("fb_rsvd", 4, 7, 0,  "FLAGB_RSVD"),
        ("rsvd3c",  4, 2, 0,  "RSVD_3C"),
        ("rsvd7c",  6, 4, 0,  "RSVD_7C"),
        ("rq8",     9, 2, 3,  "RQ8"),          # SKIP_RQ job: RQ8 must read 0
        ("sc32",    10, 1, 6, "SC32"),         # SKIP_RQ job: SCALED32 must read 0
        ("acc",     7, 0, 11, "ACC"),          # K=1 N=1 job
        ("acc",     35, 1, 0, "ACC"),          # last job
    ]
    for kind, job, pix, lane, field in inj:
        lane_re = "-" if field.endswith("RSVD") or field.startswith("RSVD") else str(lane)
        cases.append(Case("inject %s job %d pix %d lane %d" % (kind, job, pix, lane),
                          ["--inject", "%s:%d:%d:%d" % (kind, job, pix, lane)],
                          [r"^RESULT: FAIL \(", r"^SMOKE: FAIL ", mismatch(job, pix, lane_re, field),
                           r"^JOB %d: FAIL " % job, r"^FAULT-TEST: PASS$",
                           r"^MOCK: bus_errors=0 res_reads_beyond_npix=0 "],
                          [r"^TRAP", r"ABORT"], job_fail={job}))
    cases.append(Case("inject swapped pixels 0 and 1 in job 4", ["--inject", "swap:4:0:0"],
                      [r"^RESULT: FAIL \(", r"^MISMATCH job=4 pix=[01] ", r"^JOB 4: FAIL ", r"^FAULT-TEST: PASS$"],
                      [r"^TRAP", r"ABORT"], job_fail={4}))

    cases += [
        Case("job 5 hangs", ["--hang", "5"],
             [r"^JOB 5: FAIL timeout ", r"^ENGINE: recovery soft_reset rc=0 ", r"^RESULT: FAIL \(", r"^SMOKE: FAIL ",
              r"^FAULT-TEST: PASS$", r"^MOCK: bus_errors=0 "],
             [r"^TRAP", r"ABORT", r"^MISMATCH"], job_fail={5}),
        Case("jobs 5,6,7 hang: abort after 3 in a row", ["--hang", "5,6,7"],
             [r"^JOB 5: FAIL timeout ", r"^JOB 6: FAIL timeout ", r"^JOB 7: FAIL timeout ",
              r"^RESULT: ABORT after 3 consecutive engine failures, 28 jobs skipped$", r"^RESULT: FAIL \(.*skipped=28",
              r"^SMOKE: FAIL ", r"^HB 1$"],
             [r"^TRAP", r"^JOB 8: "], job_fail={5, 6, 7}),
        Case("job 7 raises a spurious fault", ["--fault", "7"],
             [r"^JOB 7: FAIL fault ", r"^ENGINE: recovery soft_reset rc=0 ", r"^RESULT: FAIL \(", r"^SMOKE: FAIL ",
              r"^FAULT-TEST: PASS$"],
             [r"^TRAP", r"ABORT"], job_fail={7}),
        Case("job 9 reports a wrong JOB_DONE_ID", ["--wrong-id", "9"],
             [r"^JOB 9: FAIL .* ctl: done_id=0x49\(want 0x9\) ", r"^RESULT: FAIL \(", r"^SMOKE: FAIL "],
             [r"^TRAP", r"ABORT"], job_fail={9}),
        Case("IRQ_STATUS.JOB_DONE latch never set (DONE alone completes the job)", ["--no-irq-latch"],
             [r"^NOTE: job 1 completed with STATUS.DONE but no IRQ_STATUS.JOB_DONE latch$",
              r"^RESULT: PASS \(jobs=\d+, lanes=\d+\)$", r"^FAULT-TEST: PASS$",
              r"^SMOKE: PASS \(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS\) notes=\d+$", r"^HB 1$"],
             [r"FAIL", r"MISMATCH", r"^TRAP", r"ABORT"], job_fail=set()),
        Case("no latch AND a stale DONE: the engine cannot be told apart, FAIL cleanly",
             ["--no-irq-latch", "--sticky-done"],
             [r"^JOB 2: FAIL timeout .*\(STATUS.DONE was already set before the submit\)",
              r"^RESULT: FAIL \(", r"^SMOKE: FAIL ", r"^HB 1$"],
             [r"^TRAP", r"MISMATCH"], job_fail=None),
        Case("write-1-to-clear lands 3000 cycles late", ["--w1c-latency", "3000"], ALL_PASS_MUST, NO_FAIL, job_fail=set()),
        Case("late W1C + stale DONE + reset variants", ["--w1c-latency", "3000", "--sticky-done", "--reset-keeps-irq",
                                                         "--reset-clears-enable"], ALL_PASS_MUST, NO_FAIL, job_fail=set()),
    ]
    return cases


# ------------------------------------------------------------------------ V1 (camera) ----

class CamExpect:
    """Everything the firmware must print about the synthetic scene, from the independent model."""

    def __init__(self, oracle, corrupt_k=None):
        ws = cm.words()
        self.sum_hw = cm.cap_sum(ws)                        # the hardware sums what it stored ...
        if corrupt_k is not None:
            ws[2 * corrupt_k] ^= 8                          # ... a read-out error is not in it
        self.sum_fw = cm.cap_sum(ws)
        self.gray = cm.gray_image(ws)
        self.stats = cm.stats(self.gray)
        self.rows = cm.ascii_rows(self.gray)
        res, _ = cm.engine_expected(oracle, self.gray)
        self.out0 = res[0]
        self.total = sum(sum(r) for r in res)
        self.names = [f[0] for f in cm.FILTERS]

    def lines(self, sum_ok=True):
        pat = [
            r"^CAM: ID=0x43414d31 \(CAM1\)$",
            r"^CAM: state=RUN cfg_done=1 cfg_error=0 pclk_alive=1 vsync_seen=1 pclk_khz=84028 frame_cnt=\d+ "
            r"cfg_ms=\d+ pclk_ms=\d+ waited_ms=\d+ sys_cam_alive=1$",
            r"^CAM-CAP: PASS meas=1280x720 count=14400 dim=160x90 sum=0x%08x cap_ms=\d+ frame_cnt=\d+ status=0x[0-9a-f]{8}$"
            % self.sum_hw,
            r"^CAM-SUM: %s hw=0x%08x fw=0x%08x \(7200 words of the BUF window\)$"
            % ("PASS" if sum_ok else "FAIL", self.sum_hw, self.sum_fw),
            r"^CAM-GRAY: min=%d max=%d mean=%d n=14400$" % self.stats,
            r"^CAM-ART: 40x22 preview of the 160x90 gray image, ramp \[ \.:-=\+\*#%@\] dark->bright$",
        ]
        pat += [r"^CAM-ART %02d \|%s\|$" % (i, re.escape(row)) for i, row in enumerate(self.rows)]
        pat += [
            r"^CAM-FILTERS: %s$" % " ".join(self.names),
            r"^CAM-FILTERS: windows x=64\+4\*i \(i=0\.\.7\) y=43\.\.46, input = gray-128, K=1 block, N=8 pixels$",
            r"^CAM-OUT: pix0 %s$" % " ".join("%s=%d" % (n, v) for n, v in zip(self.names, self.out0)),
            r"^CAM-OUT: sum8x12=%d$" % self.total,
        ]
        return pat


def pgm_extra(gray, count=1):
    """The PGM on the wire: byte-exact marker / header / end marker, and tools/cam_pgm_extract.py finds `count` images."""
    def check(lines, raw):
        i = raw.find(b"@@EITS-CAM-PGM-BEGIN@@ w=160 h=90 bytes=14400\r\n")
        if i < 0:
            return ["PGM begin marker missing"]
        j = i + len(b"@@EITS-CAM-PGM-BEGIN@@ w=160 h=90 bytes=14400\r\n")
        hdr = b"P5\n160 90\n255\n"
        if raw[j:j + len(hdr)] != hdr:
            return ["PGM header wrong: %r" % raw[j:j + 20]]
        data = raw[j + len(hdr):j + len(hdr) + cm.N_PIX]
        if data != bytes(gray):
            bad = sum(1 for a, b in zip(data, bytes(gray)) if a != b)
            return ["PGM pixels differ from the model in %d of %d bytes" % (bad, cm.N_PIX)]
        if b"\r\n@@EITS-CAM-PGM-END@@\r\n" not in raw[j + len(hdr) + cm.N_PIX:j + len(hdr) + cm.N_PIX + 40]:
            return ["PGM end marker missing right after the 14400 bytes"]
        try:
            imgs = ce.extract_all(raw)
        except ValueError as e:
            return ["cam_pgm_extract: %s" % e]
        if len(imgs) != count or any(img != cm.pgm_bytes(gray) for img in imgs):
            return ["cam_pgm_extract found %d images (expected %d) or they differ from the model" % (len(imgs), count)]
        return []
    return check


def cfg_ms_between(lo, hi):
    def check(lines, raw):
        m = re.search(r"^CAM: state=RUN .* cfg_ms=(\d+) ", "\n".join(lines), re.M)
        if not m or not (lo <= int(m.group(1)) <= hi):
            return ["cfg_ms=%s not in %d..%d" % (m.group(1) if m else None, lo, hi)]
        return []
    return check


def build_cases_v1(oracle):
    ex = CamExpect(oracle)
    cam_ok = ex.lines()
    smoke_ok = r"^SMOKE: PASS \(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=PASS\)$"
    result_ok = r"^CAM-RESULT: PASS \(bringup=PASS capture=PASS sum=PASS engine=PASS\)$"
    engine_ok = r"^CAM-ENGINE: PASS cycles=\d+ macs=1536 rate=\d+MMAC/s name=cam_filters k=1 n=8$"
    mock_ok = r"^MOCK: bus_errors=0 res_reads_beyond_npix=0 .*cam_ctrl_bad=0 cam_buf_early=0 "
    base = V1_V0_MUST + cam_ok + [engine_ok, result_ok, smoke_ok, mock_ok]

    def fail_cam(reason_re, result_re, v0_ok=True):
        return (V1_V0_MUST if v0_ok else []) + [
            reason_re, result_re,
            r"^SMOKE: FAIL \(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=FAIL\)$",
            r"^HB 1$", mock_ok]

    no_frame = [r"^CAM-CAP", r"^CAM-SUM", r"^CAM-GRAY", r"^CAM-ART", r"^CAM-ENGINE", r"^CAM-OUT", r"^TRAP"]
    skip_all = r"^CAM-RESULT: FAIL \(bringup=FAIL capture=SKIP sum=SKIP engine=SKIP\)$"

    cases = [
        Case("V1 baseline: bring-up, capture, sum, statistics, preview, filter bank on the engine",
             ["--hb", "3"], base + [r"^HB 3$", r"cam_arms=1$"], NO_FAIL, job_fail=set(), exe="v1"),
        Case("V1 sensor needs 2.5 s (still inside the 3 s bound)", ["--cam-cfg-ms", "2500"], base, NO_FAIL,
             job_fail=set(), exe="v1", extra=[cfg_ms_between(1000, 3000)]),
        Case("V1 'r' re-runs the camera test too", ["--rx", "r", "--hb", "3"],
             base + [r"^SMOKE-RERUN: run=2$", r"cam_arms=2$"], NO_FAIL, job_fail=set(), exe="v1",
             extra=[lambda lines, raw: [] if sum(1 for l in lines if l.startswith("CAM-RESULT: PASS")) == 2
                    else ["expected two CAM-RESULT: PASS lines"]]),
        Case("V1 with the stale-DONE / late-W1C / reset variants of the engine", ["--sticky-done", "--w1c-latency", "3000",
                                                                                   "--reset-keeps-irq", "--reset-clears-enable"],
             base, NO_FAIL, job_fail=set(), exe="v1"),
        Case("V1 sensor never comes up: no ACK on SCCB (CFG_ERROR)", ["--cam-nack"],
             fail_cam(r"^CAM: FAIL no-sensor reason=cfg_error ", skip_all), no_frame, job_fail=set(), exe="v1"),
        Case("V1 sensor never comes up: sequencer stuck in PWDN (no XCLK)", ["--cam-stuck"],
             fail_cam(r"^CAM: FAIL no-sensor reason=cfg_timeout .* state=PWDN ", skip_all), no_frame, job_fail=set(), exe="v1"),
        Case("V1 sensor needs 4.5 s: bounded wait gives up after 3 s", ["--cam-cfg-ms", "4500"],
             fail_cam(r"^CAM: FAIL no-sensor reason=cfg_timeout .* state=RUN ", skip_all), no_frame, job_fail=set(), exe="v1",
             extra=[lambda lines, raw: [] if any(re.search(r"waited_ms=(29\d\d|30\d\d)\b", l) for l in lines)
                    else ["the failing bring-up did not wait about 3000 ms"]]),
        Case("V1 configured but no PCLK", ["--cam-no-pclk"],
             fail_cam(r"^CAM: FAIL no-sensor reason=no_pclk ", skip_all), no_frame, job_fail=set(), exe="v1"),
        Case("V1 wrong CAM.ID", ["--cam-bad-id"],
             fail_cam(r"^CAM: FAIL bad-id ", skip_all), no_frame, job_fail=set(), exe="v1"),
        Case("V1 firmware on a bitstream without the camera: the CAM slot is never touched", ["--no-cam"],
             fail_cam(r"^CAM: FAIL no-camera SYS.FEATURES=0x00000001 ", skip_all) + [r"cam_accesses=0 "],
             no_frame, job_fail=set(), exe="v1"),
        Case("V1 capture never finishes (no VSYNC)", ["--cam-cap-hang"],
             fail_cam(r"^CAM: FAIL capture-timeout ", r"^CAM-RESULT: FAIL \(bringup=PASS capture=FAIL sum=SKIP engine=SKIP\)$"),
             [r"^CAM-SUM", r"^CAM-GRAY", r"^CAM-ENGINE", r"^TRAP"], job_fail=set(), exe="v1"),
        Case("V1 ARM ignored by the camera", ["--cam-ignore-arm", "0"],
             fail_cam(r"^CAM: FAIL arm-ignored ", r"^CAM-RESULT: FAIL \(bringup=PASS capture=FAIL sum=SKIP engine=SKIP\)$"),
             [r"^CAM-SUM", r"^CAM-GRAY", r"^CAM-ENGINE", r"^TRAP"], job_fail=set(), exe="v1"),
        Case("V1 second ARM ignored: a stale CAP_DONE must not pass for a new frame", ["--cam-ignore-arm", "1", "--rx", "r", "--hb", "3"],
             base + [r"^SMOKE-RERUN: run=2$", r"^CAM: FAIL arm-ignored ", r"^HB 3$",
                     r"^CAM-RESULT: FAIL \(bringup=PASS capture=FAIL sum=SKIP engine=SKIP\)$"],
             [r"^TRAP"], job_fail=None, exe="v1"),
    ]

    # a corrupted word of the BUF window: CAP_SUM (what the hardware stored) no longer matches the read-out
    for k in (0, 1234, 7199):
        exk = CamExpect(oracle, corrupt_k=k)
        cases.append(Case("V1 corrupted buffer word k=%d -> CAM-SUM: FAIL" % k, ["--cam-corrupt", str(k)],
                          V1_V0_MUST + exk.lines(sum_ok=False) +
                          [engine_ok,                   # the windows of the engine job are away from the flipped pixel
                           r"^CAM-RESULT: FAIL \(bringup=PASS capture=PASS sum=FAIL engine=PASS\)$",
                           r"^SMOKE: FAIL \(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=FAIL\)$", mock_ok],
                          [r"^TRAP", r"ABORT"], job_fail=set(), exe="v1"))

    # a corrupted RESULT of the camera engine job itself (job code 0x90 = 144)
    cases.append(Case("V1 corrupted engine result of the camera job", ["--inject", "acc:144:3:5"],
                      V1_V0_MUST + [r"^CAM-SUM: PASS ", r"^CAM-ENGINE: FAIL .* mismatches=1$",
                                    r"^MISMATCH job=1000 pix=3 lane=5 field=ACC ",
                                    r"^CAM-RESULT: FAIL \(bringup=PASS capture=PASS sum=PASS engine=FAIL\)$",
                                    r"^SMOKE: FAIL \(sys=PASS engine=PASS windows=PASS jobs=PASS fault=PASS cam=FAIL\)$"],
                      [r"^TRAP"], job_fail=set(), exe="v1"))

    # PGM dump build
    cases.append(Case("V1 + EITS_CAM_DUMP: the PGM on the serial port equals the model's gray image",
                      ["--hb", "2"], base + [r"cam_dump=1", r"^@@EITS-CAM-PGM-BEGIN@@ w=160 h=90 bytes=14400$",
                                             r"^@@EITS-CAM-PGM-END@@$"],
                      [r"^TRAP", r"^NOTE"], job_fail=set(), exe="v1d", extra=[pgm_extra(ex.gray)]))
    cases.append(Case("V1 + EITS_CAM_DUMP + 'r': the extractor finds both images of the capture",
                      ["--rx", "r", "--hb", "3"], base + [r"^SMOKE-RERUN: run=2$"], [r"^TRAP", r"^NOTE"],
                      job_fail=set(), exe="v1d", extra=[pgm_extra(ex.gray, count=2)]))
    return cases


def check_case(exes, case, ctx):
    rc, lines, err, raw = run(exes[case.exe], case.args)
    problems = []
    if rc != 0:
        problems.append("exit status %d" % rc)
    text = "\n".join(lines)
    for pat in case.must:
        if pat and not re.search(pat, text, re.M):
            problems.append("missing: " + pat)
    for pat in case.must_not:
        m = re.search(pat, text, re.M)
        if m:
            problems.append("unexpected: " + pat + " -> " + text[max(0, m.start() - 20):m.end() + 40].split("\n")[0])
    if not case.buserr_ok and err.strip():
        problems.append("bus errors on stderr: " + err.strip().splitlines()[0])
    for fn in case.extra:
        problems += fn(lines, raw)

    # per-job accounting (table jobs only: "JOB <n>: ..." without a suffix)
    jobs = {}
    for ln in lines:
        m = re.match(r"^JOB (\d+): (PASS|FAIL)", ln)
        if m:
            jobs[int(m.group(1))] = m.group(2)
    if case.job_fail is not None:
        failed = {n for n, v in jobs.items() if v == "FAIL"}
        if case.job_fail == set():
            if len(jobs) != ctx["jobs"] or failed:
                problems.append("expected %d PASS jobs, got %d jobs with failures %s" % (ctx["jobs"], len(jobs), sorted(failed)))
        elif failed != case.job_fail:
            problems.append("failing jobs %s, expected %s" % (sorted(failed), sorted(case.job_fail)))
    if case.name == "baseline" or case.job_fail == set():
        m = re.search(r"^RESULT: PASS \(jobs=(\d+), lanes=(\d+)\)$", text, re.M)
        if m:
            if int(m.group(1)) != ctx["jobs"]:
                problems.append("jobs=%s, job table has %d" % (m.group(1), ctx["jobs"]))
            if ctx["lanes"] is not None and int(m.group(2)) != ctx["lanes"]:
                problems.append("lanes=%s, expected %d from the job dump" % (m.group(2), ctx["lanes"]))
    n_mis = sum(1 for ln in lines if ln.startswith("MISMATCH "))
    if n_mis > 8 * (2 if "--rx" in case.args else 1):
        problems.append("%d MISMATCH lines printed (limit 8 per run)" % n_mis)
    return problems, lines


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--exe", required=True, help="mock_run (V0 firmware)")
    ap.add_argument("--exe-v1", help="mock_run_v1 (firmware built with -DEITS_V1_CAMERA=1)")
    ap.add_argument("--exe-v1-dump", help="mock_run_v1d (... and -DEITS_CAM_DUMP=1)")
    ap.add_argument("--jobs-dump", help="host/jobs_dump.txt: used to cross-check the lane count")
    ap.add_argument("--oracle", default=gv.DEFAULT_ORACLE)
    ap.add_argument("--verbose", action="store_true")
    args = ap.parse_args()

    exes = {"v0": args.exe, "v1": args.exe_v1, "v1d": args.exe_v1_dump}

    # job count and lane count from the firmware's own FW line / the independent dump
    rc, lines, _, _ = run(args.exe, ["--hb", "1"])
    m = re.search(r"^FW: ae350_smoke V0 jobs=(\d+) ", "\n".join(lines), re.M)
    if not m:
        print("MOCK-TESTS: FAIL no FW line in the baseline run")
        return 1
    ctx = {"jobs": int(m.group(1)), "lanes": None}
    if args.jobs_dump:
        lanes = 0
        with open(args.jobs_dump) as f:
            for ln in f:
                t = ln.split()
                if t and t[0] == "JOB":
                    lanes += int(t[3]) * 12
        ctx["lanes"] = lanes

    cases = build_cases()
    if args.exe_v1:
        oracle, _ = gv.load_oracle(args.oracle)
        v1 = build_cases_v1(oracle)
        if not args.exe_v1_dump:
            v1 = [c for c in v1 if c.exe != "v1d"]
        cases += v1
    failed = 0
    for c in cases:
        problems, lines = check_case(exes, c, ctx)
        if problems:
            failed += 1
            print("MOCK-TESTS: FAIL %-52s" % c.name)
            for p in problems[:6]:
                print("    " + p)
            if args.verbose:
                print("\n".join("    | " + ln for ln in lines))
        else:
            print("MOCK-TESTS: ok   %s" % c.name)
    n_v1 = sum(1 for c in cases if c.exe != "v0")
    print("MOCK-TESTS: %s (%d cases = %d V0 + %d V1, %d failed; %d jobs, lanes %s)"
          % ("PASS" if failed == 0 else "FAIL", len(cases), len(cases) - n_v1, n_v1, failed, ctx["jobs"], ctx["lanes"]))
    return 0 if failed == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
