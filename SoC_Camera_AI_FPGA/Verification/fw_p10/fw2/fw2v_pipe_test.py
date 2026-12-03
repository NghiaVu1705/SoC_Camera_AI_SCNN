#!/usr/bin/env python3
"""fw2v_pipe_test.py - the lane's host-side sender (tools/send_bundle.py) against the boot loader, driven by this suite.

The loader runs as t_boot_serve (own DDR model, own image check); the sender is the lane's tool, started with --exec.  The
runs below use the fault injection that the tool documents (--fault ...), and check both ends: the exit status of the sender
and the verdict file of the loader (the staged image compared with the bundles).  Nothing here uses the lane's tests.

usage: fw2v_pipe_test.py --serve EXE --sender send_bundle.py --program P --records R --workdir DIR
Exit 0 only when every run behaves as expected.  Prints FW2V-PIPE: PASS checks=N errors=0 | FAIL ...
"""
import argparse
import os
import shlex
import subprocess
import sys
import time

sys.dont_write_bytecode = True


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--serve", required=True)
    ap.add_argument("--sender", required=True)
    ap.add_argument("--program", required=True)
    ap.add_argument("--records", required=True)
    ap.add_argument("--workdir", required=True)
    a = ap.parse_args()
    os.makedirs(a.workdir, exist_ok=True)
    checks = errors = 0

    def chk(cond, msg):
        nonlocal checks, errors
        checks += 1
        if not cond:
            errors += 1
            print("FW2V-PIPE: FAIL " + msg)

    # name, extra sender args, sender must succeed, loader must hold a good image
    runs = [
        ("clean", [], True, True),
        ("corrupt frame 3", ["--fault", "corrupt:3"], True, True),
        ("dropped frame 5", ["--fault", "drop:5"], True, True),
        ("duplicated frame 7", ["--fault", "dup:7"], True, True),
        ("garbage before frame 2", ["--fault", "garbage:2"], True, True),
        ("oversize frame 4", ["--fault", "oversize:4"], True, True),
        ("lost reply 9", ["--fault", "lose-reply:9"], True, True),
        ("flipped data byte (only END can see it)", ["--fault", "payload:10", "--restarts", "2"], True, True),
        ("wrong program digest in the first START", ["--fault", "lie-sha", "--restarts", "2"], True, True),
        ("wrong record digest in the first START", ["--fault", "lie-rec-sha", "--restarts", "2"], True, True),
        ("flipped data byte, no restarts allowed", ["--fault", "payload:10", "--restarts", "0"], False, False),
        ("stream cut short", ["--fault", "truncate:100"], False, False),
    ]
    for i, (name, extra, want_ok, want_img) in enumerate(runs):
        verdict = os.path.join(a.workdir, "verdict_%02d.txt" % i)
        if os.path.exists(verdict):
            os.remove(verdict)
        serve = "%s %s %s %s" % (shlex.quote(a.serve), shlex.quote(a.program), shlex.quote(a.records), shlex.quote(verdict))
        cmd = [sys.executable, "-B", a.sender, "--program", a.program, "--records", a.records, "--exec", serve, "--timeout-ms", "300",
               "--end-timeout-ms", "20000"] + extra
        t0 = time.time()
        try:
            p = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=300)
            rc, out = p.returncode, p.stdout.decode("utf-8", "replace")
        except subprocess.TimeoutExpired as e:
            rc, out = 124, (e.stdout or b"").decode("utf-8", "replace") + "<timeout>"
        dt = time.time() - t0
        v = open(verdict).read().strip() if os.path.exists(verdict) else "no verdict (the loader did not finish)"
        chk((rc == 0) == want_ok, "%s: sender exit status %d, expected %s\n%s" % (name, rc, "0" if want_ok else "non-zero", out[-600:]))
        if want_img:
            chk(v.startswith("OK"), "%s: loader verdict '%s'" % (name, v))
        else:
            chk(not v.startswith("OK"), "%s: the loader holds a good image after a transfer that must fail ('%s')" % (name, v))
        print("FW2V-PIPE: %-44s sender rc=%d loader=%s (%.1fs)" % (name, rc, v, dt))
    if errors:
        print("FW2V-PIPE: FAIL checks=%d errors=%d" % (checks, errors))
        return 1
    print("FW2V-PIPE: PASS checks=%d errors=0" % checks)
    return 0


if __name__ == "__main__":
    sys.exit(main())
