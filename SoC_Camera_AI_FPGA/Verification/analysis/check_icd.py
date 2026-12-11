#!/usr/bin/env python3
"""check_icd.py - machine cross-check of the P10 interface contract (ICD).

    Spec Appendix D (authoritative)  <->  RTL (src/rtl_p10)  <->  firmware (firmware/target/ae350_smoke)

One line per check:   ICD-nnn PASS|FAIL|BLOCKED <what> (spec=.. rtl=.. fw=..) [<failing pairs>]
Exit code: 0 all PASS; 1 at least one FAIL (or the expectation of --expect-deviations is violated);
           2 usage/internal error; 3 a required tool is missing (BLOCKED) and nothing FAILed.

Usage
  check_icd.py [--root DIR] [-v] [--only N[,N..]] [--no-sim]   run all checks on a package tree
  check_icd.py --list                                         list the check IDs and titles
  check_icd.py --methods                                      print the extraction method and its limits
  check_icd.py --expect-deviations [--root DIR]               regression: on the pristine as-built tree
                                                              assert that exactly the recorded IDs FAIL
  check_icd.py --self-test                                    --expect-deviations, one fixed-tree run per deviation
                                                              group, all groups fixed (zero FAIL) and 24 planted
                                                              mutations that must flip checks (about 2.5 minutes)

--root defaults to the package this script lives in (the campaign alias is /tmp/eits_pkg).
Nothing is written into the package: scratch builds go to a temporary directory.
VM-10b (Verification Plan), P8-09b (RTL Plan), F7-06 (Firmware Plan).
"""
import argparse
import json
import os
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)

from icd_common import REGISTRY, error_values, failing_ids, run_checks, summarize   # noqa: E402
import icd_ctx                                       # noqa: E402

CHECK_MODULES = ["icd_checks_csr", "icd_checks_desc", "icd_checks_mem", "icd_checks_pkt", "icd_checks_sim", "icd_checks_doc"]
BACKUP_ROOT = "/tmp/eits_p10_backup/20261111_110037"
FIXTURES = os.path.join(HERE, "icd_fixtures")

METHODS = """\
EXTRACTION METHOD (what each source is read with) AND ITS LIMITS
 Spec     Appendix D tables/paragraphs of the LaTeX source are parsed (icd_spec.py): cell text with
          '[msb:lsb] NAME' fields, byte tables, anchored sentences.  Text after 'RTL lech' (as-built
          notes) is ignored.  A re-worded paragraph makes the extractor fail -> the check FAILs.
 RTL      Verilog source is tokenised and parsed (icd_vlog.py): constants, widths, assigns, always-block
          statement trees, case tables (the APB read mux and write block), concatenation layouts, reset
          branches, module instances.  Registers are located by the signal that reads them back
          (alias table in icd_checks_csr.py), fields by name regexes.  It does not elaborate: parameter
          overrides at an instance and generate-block statements are not analysed; a renamed signal
          makes the check FAIL until the alias is updated (never PASS).
 Firmware '#define' macros of src/*.h are evaluated; function bodies of the ICD-relevant routines are
          matched against explicit patterns (icd_fw.py); small host programs built with the host cc from
          the real .c files print CRC values, header/spool bytes and DMA words (executed checks are
          decisive where both exist); tools/gen_p10_program.py is run into a scratch directory and its
          descriptor/parameter sections are decoded with the Spec field positions.
 Simulation iverilog testbenches are generated at run time (icd_sim.py): the DUT port list is read from
          its source, inputs default to 0, the closure of instantiated modules is compiled and a short
          program drives the APB window (ICD-400..404: reset values, HOST_CTRL read-modify-write,
          SCOREBOARD2 after a dispatch and a node fault, the dependency fault), the arbiter request/data
          channels (ICD-199/200 fallback, ICD-405: native-UI command, address unit, write mask) and the
          event spool (ICD-410: the header it writes is fed to the real firmware parser).  They depend
          on the documented interface protocols, not on internal signal names; a renamed port makes the
          testbench fail to compile and the check FAIL.  --no-sim / missing iverilog -> BLOCKED.
 DDR rule ICD-197/242 read mem.c as compiled with EITS_P10_FW (icd_cflow.py): the memory primitives must
          reach any byte/halfword helper only under a negative DDR-window test of each pointer operand
          (else-part, early return, `!IS_DDR(x)`), and the window predicate must equal the Spec bound
          (below 1 GiB).  Not looked into: the word-granular eits_p10_ddr_* helpers themselves.
 Not covered here (other plan items): DDR native-UI one-beat-per-command and data/command ordering,
          ring full/empty and drain backpressure behaviour (ICD-279 reads the source only), CRC-32
          parallelism, Q1 timing enforcement of the lamp core, numeric results.  They need dedicated
          simulation (VM-02b/c, VM-06b, VM-08).
"""


def load_checks():
    import importlib
    for m in CHECK_MODULES:
        try:
            importlib.import_module(m)
        except ImportError as e:               # a module of a later development step may not exist yet
            if getattr(e, "name", "") != m:
                raise
    return sorted(REGISTRY, key=lambda c: c.num)


def parse_only(s):
    out = set()
    for tok in s.split(","):
        tok = tok.strip().upper().replace("ICD-", "")
        if not tok:
            continue
        if "-" in tok:
            a, b = tok.split("-", 1)
            out.update(range(int(a), int(b.replace("ICD-", "")) + 1))
        else:
            out.add(int(tok))
    return out


def load_expected():
    p = os.path.join(FIXTURES, "expected_backup_fail.json")
    if not os.path.exists(p):
        raise SystemExit("ICD-EXPECT FAIL missing fixture %s" % p)
    return json.load(open(p))


def run_tree(root, only=None, verbose=False, sim=True, out=None, quiet=False):
    ctx = icd_ctx.Ctx(root, sim=sim)
    sink = out if out is not None else sys.stdout
    if quiet:
        class _Null(object):
            def write(self, s):
                pass
        sink = _Null()
    return run_checks(ctx, only=only, verbose=verbose, out=sink)


def print_summary(results, root):
    s = summarize(results)
    pairs = " ".join("%s:%d" % (k, v) for k, v in sorted(s["pairs"].items())) or "none"
    print("ICD-SUMMARY root=%s checks=%d pass=%d fail=%d blocked=%d failing-pairs[%s]" % (
        root, s["checks"], s["pass"], s["fail"], s["blocked"], pairs))
    if s["fail"]:
        print("ICD-FAILING " + " ".join(failing_ids(results)))
    verdict = "FAIL" if s["fail"] else ("BLOCKED" if s["blocked"] else "PASS")
    print("ICD: %s" % verdict)
    return 1 if s["fail"] else (3 if s["blocked"] else 0)


def expect_deviations(root, verbose=False, sim=True):
    exp = load_expected()
    results = run_tree(root, verbose=verbose, sim=sim, out=sys.stdout)
    got = set(failing_ids(results))
    want = set(exp["fail"].keys())
    unexpected_fail = sorted(got - want)
    unexpected_pass = sorted(want - got)
    by = {}
    for cid, tag in exp["fail"].items():
        by.setdefault(tag, []).append(cid)
    print("ICD-EXPECT tree=%s checks=%d expected-fail=%d got-fail=%d" % (root, len(results), len(want), len(got)))
    for tag in sorted(by):
        ids = sorted(by[tag])
        state = "FAIL (as expected)" if all(i in got for i in ids) else "NOT ALL FAILING"
        print("ICD-EXPECT %-22s %s  %s" % (tag, state, " ".join(ids)))
    ok = not unexpected_fail and not unexpected_pass
    for cid in unexpected_fail:
        print("ICD-EXPECT UNEXPECTED-FAIL %s" % cid)
    for cid in unexpected_pass:
        print("ICD-EXPECT UNEXPECTED-PASS %s (a recorded deviation no longer fails)" % cid)
    blocked = sum(1 for _, r in results if r.blocked)
    if blocked:
        print("ICD-EXPECT BLOCKED %d check(s) could not run; cannot assert" % blocked)
        ok = False
    # a recorded deviation must fail because the value differs, not because an extractor broke
    for cid, src, msg in error_values(results):
        print("ICD-EXPECT EXTRACTION-ERROR %s %s: %s" % (cid, src, msg[:160]))
        ok = False
    print("ICD-EXPECT %s exact set of %d failing IDs" % ("PASS" if ok else "FAIL", len(want)))
    return 0 if ok else 1


def main(argv=None):
    ap = argparse.ArgumentParser(description="ICD cross-check: Spec Appendix D <-> RTL <-> firmware",
                                 formatter_class=argparse.RawDescriptionHelpFormatter, epilog=__doc__)
    ap.add_argument("--root", default=None, help="package root holding Documents/ and SoC_Camera_AI_FPGA/")
    ap.add_argument("--list", action="store_true", help="list check IDs and titles")
    ap.add_argument("--methods", action="store_true", help="print extraction method and limits")
    ap.add_argument("--only", default=None, help="comma separated check numbers (e.g. 50,51 or ICD-050)")
    ap.add_argument("-v", "--verbose", action="store_true", help="print the source location of each value")
    ap.add_argument("--expect-deviations", action="store_true",
                    help="assert that exactly the recorded deviations FAIL (use on the as-built backup tree)")
    ap.add_argument("--self-test", action="store_true", help="expect-deviations plus fixed-tree runs")
    ap.add_argument("--no-sim", action="store_true", help="skip the iverilog probes (ICD-4xx and the arbiter fallback): reported BLOCKED")
    args = ap.parse_args(argv)

    checks = load_checks()
    if args.methods:
        sys.stdout.write(METHODS)
        return 0
    if args.list:
        groups = {}
        try:
            groups = load_expected()["fail"]
        except (SystemExit, ValueError, KeyError):
            pass
        for c in checks:
            g = groups.get(c.cid)
            print("%s %-14s %s%s" % (c.cid, c.section, c.title, (" [%s]" % g) if g else ""))
        print("ICD-LIST %d checks (%d recorded as-built deviations, shown in [group])" % (len(checks), len(groups)))
        return 0
    def need_tree(path):
        if not os.path.isdir(os.path.join(path, "SoC_Camera_AI_FPGA")) or not os.path.isdir(os.path.join(path, "Documents")):
            print("ICD-ERROR package tree %r (needs Documents/ and SoC_Camera_AI_FPGA/) not found" % path)
            return False
        return True
    if args.self_test:
        import icd_selftest
        base = args.root or BACKUP_ROOT
        return icd_selftest.main(base, verbose=args.verbose) if need_tree(base) else 2
    root = args.root or icd_ctx.default_root()
    if args.expect_deviations:
        base = args.root or BACKUP_ROOT
        return expect_deviations(base, verbose=args.verbose, sim=not args.no_sim) if need_tree(base) else 2
    if not need_tree(root):
        return 2
    only = parse_only(args.only) if args.only else None
    results = run_tree(root, only=only, verbose=args.verbose, sim=not args.no_sim)
    return print_summary(results, root)


if __name__ == "__main__":
    try:
        rc = main()
    except SystemExit:
        raise
    except Exception as exc:                  # a checker bug must not look like a deviation (exit 1)
        import traceback
        traceback.print_exc()
        print("ICD-ERROR %s: %s" % (type(exc).__name__, exc))
        rc = 2
    sys.exit(rc)
