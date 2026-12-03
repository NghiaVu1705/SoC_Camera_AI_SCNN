"""icd_selftest.py - regression test of the ICD checker itself.

  1. as-built tree      : exactly the recorded IDs FAIL (icd_fixtures/expected_backup_fail.json)
  2. one group fixed    : for each recorded deviation group, a throw-away copy of the as-built tree gets
                          the group's minimal fix (icd_fixtures/fixes.py); exactly that group's IDs turn
                          PASS and nothing else changes
  3. every group fixed  : zero FAIL (every check can pass)
  4. mutations          : a single wrong value planted in the fully fixed copy (icd_fixtures/mutations.py)
                          makes the named checks FAIL (no vacuous PASS)
  5. variants           : other acceptable shapes of the fixed source (icd_fixtures/fixes.py VARIANTS) keep the
                          named checks PASS (no brittle PASS/FAIL on formatting)

Copies live in a temporary directory (symlink farm + the edited files); nothing is written into the
package.  A fixture whose 'old' text is not found means the as-built tree changed under the fixtures:
that is reported as STALE, never silently skipped.
"""
import importlib.util
import json
import os
import shutil
import sys
import tempfile

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
FIXDIR = os.path.join(HERE, "icd_fixtures")


def _load_data(name):
    spec = importlib.util.spec_from_file_location("icd_data_" + name, os.path.join(FIXDIR, name + ".py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def _load_fixes():
    return _load_data("fixes").GROUPS


class Stale(Exception):
    pass


def _link_dir(src, dst):
    """dst = real directory whose entries symlink to src's entries."""
    os.makedirs(dst, exist_ok=True)
    for name in os.listdir(src):
        sp, dp = os.path.join(src, name), os.path.join(dst, name)
        if not os.path.lexists(dp):
            os.symlink(sp, dp)


def _materialize(root, rel):
    """Make every directory on the way to root/rel a real directory (symlinked entries inside)."""
    cur = root
    for part in os.path.dirname(rel).split("/"):
        nxt = os.path.join(cur, part)
        if os.path.islink(nxt):
            target = os.path.realpath(nxt)
            os.unlink(nxt)
            os.makedirs(nxt)
            for name in os.listdir(target):
                os.symlink(os.path.join(target, name), os.path.join(nxt, name))
        elif not os.path.exists(nxt):
            os.makedirs(nxt)
        cur = nxt


def build_tree(base, groups, selected, tmp):
    """Mirror `base` into tmp with the edits of the selected groups applied."""
    root = os.path.join(tmp, "tree")
    os.makedirs(root)
    os.symlink(os.path.join(base, "Documents"), os.path.join(root, "Documents"))
    fpga_b = os.path.join(base, "SoC_Camera_AI_FPGA")
    fpga_t = os.path.join(root, "SoC_Camera_AI_FPGA")
    os.makedirs(fpga_t)
    os.symlink(os.path.join(fpga_b, "weights"), os.path.join(fpga_t, "weights"))
    os.makedirs(os.path.join(fpga_t, "Verification"))
    os.symlink(os.path.join(fpga_b, "Verification", "csr_docs"), os.path.join(fpga_t, "Verification", "csr_docs"))
    os.makedirs(os.path.join(fpga_t, "src"))
    for d in ("model",):
        os.symlink(os.path.join(fpga_b, "src", d), os.path.join(fpga_t, "src", d))
    for d in ("rtl_p10", "rtl_soc", "rtl_canonical"):
        _link_dir(os.path.join(fpga_b, "src", d), os.path.join(fpga_t, "src", d))
    fw_b = os.path.join(fpga_b, "firmware", "target", "ae350_smoke")
    fw_t = os.path.join(fpga_t, "firmware", "target", "ae350_smoke")
    for d in ("src", "tools", "tests"):
        _link_dir(os.path.join(fw_b, d), os.path.join(fw_t, d))
    for g in selected:
        for rel, edits in groups[g]:
            _materialize(root, rel)
            path = os.path.join(root, rel)
            if os.path.islink(path):
                text = open(os.path.realpath(path), encoding="utf-8").read()
                os.unlink(path)
            elif os.path.exists(path):
                text = open(path, encoding="utf-8").read()
            else:
                text = ""
            for ed in edits:
                if ed[0] == "write":
                    text = ed[1]
                    continue
                n = 1 if ed[0] == "sub" else 2
                cnt = text.count(ed[1])
                if cnt != n:
                    raise Stale("%s: %s edit expects %d occurrence(s) of %r, found %d" % (g, rel, n, ed[1][:50], cnt))
                text = text.replace(ed[1], ed[2])
            open(path, "w", encoding="utf-8").write(text)
    return root


def main(base, verbose=False):
    import check_icd
    from icd_common import error_values, failing_ids
    groups = _load_fixes()
    exp = json.load(open(os.path.join(FIXDIR, "expected_backup_fail.json")))["fail"]
    checks = check_icd.load_checks()
    all_ids = set("ICD-%03d" % c.num for c in checks)
    by = {}
    for cid, g in exp.items():
        by.setdefault(g, set()).add(cid)
    rc = 0
    print("ICD-SELFTEST base=%s checks=%d groups=%d expected-fail=%d" % (base, len(checks), len(by), len(exp)))
    if set(by) != set(groups):
        print("ICD-SELFTEST FAIL fixture groups differ: only-in-expected=%s only-in-fixes=%s" %
              (sorted(set(by) - set(groups)), sorted(set(groups) - set(by))))
        return 1
    base_res = check_icd.run_tree(base, quiet=True)
    got = set(failing_ids(base_res))
    errs = error_values(base_res)
    ok = got == set(exp) and not errs
    print("ICD-SELFTEST as-built            %s  fail=%d expected=%d%s%s" % (
        "PASS" if ok else "FAIL", len(got), len(exp),
        "" if got == set(exp) else "  unexpected-fail=%s unexpected-pass=%s" % (sorted(got - set(exp)), sorted(set(exp) - got)),
        "" if not errs else "  extraction-errors=%s" % errs[:3]))
    rc |= 0 if ok else 1
    tmp_root = tempfile.mkdtemp(prefix="icd_selftest_")
    try:
        for g in sorted(by):
            tmp = tempfile.mkdtemp(prefix="g_", dir=tmp_root)
            try:
                tree = build_tree(base, groups, [g], tmp)
            except Stale as e:
                print("ICD-SELFTEST %-24s STALE %s" % (g, e))
                rc |= 1
                continue
            res = check_icd.run_tree(tree, quiet=True)
            fixed = set(failing_ids(res))
            want = set(exp) - by[g]
            blocked = [c.cid for c, r in res if r.blocked]
            errs = error_values(res)
            good = fixed == want and not blocked and not errs
            print("ICD-SELFTEST %-24s %s  turns PASS: %s%s" % (
                g, "PASS" if good else "FAIL", " ".join(sorted(by[g])),
                "" if good else "  still-failing=%s newly-failing=%s blocked=%s extraction-errors=%s" % (
                    sorted(by[g] & fixed), sorted(fixed - set(exp)), blocked, errs[:3])))
            rc |= 0 if good else 1
        tmp = tempfile.mkdtemp(prefix="all_", dir=tmp_root)
        try:
            tree = build_tree(base, groups, sorted(by), tmp)
            res = check_icd.run_tree(tree, quiet=True)
            left = failing_ids(res)
            blocked = [c.cid for c, r in res if r.blocked]
            errs = error_values(res)
            good = not left and not blocked and not errs
            print("ICD-SELFTEST all-groups-fixed    %s  checks=%d fail=%d blocked=%d%s" % (
                "PASS" if good else "FAIL", len(res), len(left), len(blocked),
                "" if good else "  still-failing=%s extraction-errors=%s" % (left, errs[:3])))
            rc |= 0 if good else 1
        except Stale as e:
            print("ICD-SELFTEST all-groups-fixed    STALE %s" % e)
            rc |= 1
        muts = _load_data("mutations").MUTATIONS
        bad_muts = 0
        for name, files, expect in muts:
            tmp = tempfile.mkdtemp(prefix="m_", dir=tmp_root)
            try:
                tree = build_tree(base, dict(groups, **{name: files}), sorted(by) + [name], tmp)
            except Stale as e:
                print("ICD-SELFTEST mutation %-52s STALE %s" % (name, e))
                bad_muts += 1
                continue
            res = check_icd.run_tree(tree, only=set(expect), quiet=True)
            failing = set(failing_ids(res))
            want = set("ICD-%03d" % n for n in expect)
            good = want <= failing
            print("ICD-SELFTEST mutation %-52s %s  %s FAIL%s" % (
                name, "PASS" if good else "FAIL", " ".join(sorted(want)),
                "" if good else " (not failing: %s)" % sorted(want - failing)))
            bad_muts += 0 if good else 1
        rc |= 1 if bad_muts else 0
        bad_var = 0
        for name, files, must_pass in _load_data("fixes").VARIANTS:
            tmp = tempfile.mkdtemp(prefix="v_", dir=tmp_root)
            try:
                tree = build_tree(base, dict(groups, **{name: files}), sorted(by) + [name], tmp)
            except Stale as e:
                print("ICD-SELFTEST variant  %-52s STALE %s" % (name, e))
                bad_var += 1
                continue
            res = check_icd.run_tree(tree, only=set(must_pass), quiet=True)
            want = set("ICD-%03d" % n for n in must_pass)
            passed = set(c.cid for c, r in res if not r.blocked) - set(failing_ids(res))
            errs = error_values(res)
            good = want <= passed and not errs
            print("ICD-SELFTEST variant  %-52s %s  %s PASS%s" % (
                name, "PASS" if good else "FAIL", " ".join(sorted(want)),
                "" if good else " (not passing: %s%s)" % (sorted(want - passed), " extraction-errors=%s" % errs[:2] if errs else "")))
            bad_var += 0 if good else 1
        rc |= 1 if bad_var else 0
    finally:
        shutil.rmtree(tmp_root, ignore_errors=True)
    print("ICD-SELFTEST %s" % ("PASS" if rc == 0 else "FAIL"))
    return rc
