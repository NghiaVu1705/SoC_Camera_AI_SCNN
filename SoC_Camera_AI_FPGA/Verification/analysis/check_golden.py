#!/usr/bin/env python3
"""check_golden.py - V0-10: integrity gate for the external golden data.

Golden directory: --golden DIR, else $EITS_GOLDEN, else the default
hw_handoff_v1/golden path (golden_io.DEFAULT_GOLDEN). The data are only read, never copied.

Checks, in order:
  1. the manifest inside the golden directory is byte-identical (SHA-256) to
     src/model/golden_manifest.json, and that package copy matches its pin in
     src/model/SHA256SUMS.txt;
  2. the manifest lists the expected number of files (403);
  3. every listed file exists with the manifest size and SHA-256;
  4. manifest self-consistency: bytes == C*H*W*itemsize, unique paths and keys, known
     kinds and dtypes, head SHA-256 values tie to the bundle record, the warm chain
     hands frame 0 state_out to frame 1 state_in.
Unlisted files in the golden directory are reported (NOTE) but do not fail the gate.

Last line: 'GOLDEN PASS files=403' (rc 0), 'GOLDEN FAIL ...' (rc 1) or
'BLOCKED: golden directory not found: <dir>' (rc 3). rc 2 is a usage error.
    check_golden.py [--golden DIR] [--manifest FILE] [--expect-files N]
    check_golden.py --selftest        mutation tests of the gate on a synthetic golden tree
"""
import argparse
import hashlib
import json
import os
import shutil
import sys
import tempfile

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import golden_io as gio  # noqa: E402

MAX_LISTED = 12


def _pin_in_sums(pkg_manifest):
    """SHA-256 recorded for the package manifest in the SHA256SUMS.txt next to it
    (None when there is no such file or no such line)."""
    sums = os.path.join(os.path.dirname(pkg_manifest), "SHA256SUMS.txt")
    if not os.path.isfile(sums):
        return None
    want = gio.MANIFEST_NAME
    with open(sums, "r") as f:
        for line in f:
            parts = line.split()
            if len(parts) == 2 and os.path.normpath(parts[1].lstrip("*")) == want:
                return parts[0]
    return None


def check(golden=None, pkg_manifest=None, expect_files=gio.EXPECTED_FILES, say=print,
          check_pin=True):
    """Run the gate. Returns the exit code (0 PASS, 1 FAIL, 3 BLOCKED)."""
    try:
        root = gio.require_golden_dir(golden)
    except gio.GoldenBlocked as e:
        say("BLOCKED: %s" % e)
        return 3
    pkg_manifest = pkg_manifest or gio.PKG_MANIFEST
    problems = []

    def bad(msg):
        problems.append(msg)

    say("golden dir   : %s" % root)
    say("package copy : %s" % pkg_manifest)
    if not os.path.isfile(pkg_manifest):
        say("GOLDEN FAIL package manifest not found")
        return 1
    pkg_sha = gio.sha256_file(pkg_manifest)
    dir_manifest = os.path.join(root, gio.MANIFEST_NAME)
    if not os.path.isfile(dir_manifest):
        bad("golden directory has no %s" % gio.MANIFEST_NAME)
    else:
        dir_sha = gio.sha256_file(dir_manifest)
        say("manifest SHA-256: golden dir %s, package %s -> %s"
            % (dir_sha, pkg_sha, "MATCH" if dir_sha == pkg_sha else "MISMATCH"))
        if dir_sha != pkg_sha:
            bad("manifest SHA-256 differs between the golden directory and the package")
    if check_pin:
        pin = _pin_in_sums(pkg_manifest)
        if pin is None:
            say("NOTE: no pin for %s in SHA256SUMS.txt next to the package manifest" % gio.MANIFEST_NAME)
        else:
            say("package manifest pin (SHA256SUMS.txt): %s" % ("MATCH" if pin == pkg_sha else "MISMATCH"))
            if pin != pkg_sha:
                bad("package manifest does not match its pin in SHA256SUMS.txt")

    try:
        with open(pkg_manifest, "r") as f:
            manifest = json.load(f)
        entries = [gio.Entry(e) for e in manifest["files"]]
    except (ValueError, KeyError, TypeError) as e:
        say("GOLDEN FAIL package manifest unreadable: %s" % e)
        return 1
    n = len(entries)
    say("manifest lists %d files (expected %d)" % (n, expect_files))
    if n != expect_files:
        bad("manifest lists %d files, expected %d" % (n, expect_files))

    # manifest self-consistency
    seen_path, seen_key, total = set(), set(), 0
    for e in entries:
        if e.path in seen_path or e.key() in seen_key:
            bad("duplicate manifest entry %s" % e.path)
        seen_path.add(e.path)
        seen_key.add(e.key())
        if e.kind not in gio.KINDS:
            bad("%s: unknown kind %r" % (e.path, e.kind))
        if e.shape is not None:
            if e.dtype not in gio.DTYPES:
                bad("%s: unsupported dtype %r" % (e.path, e.dtype))
            elif e.nbytes != e.numel * e.itemsize:
                bad("%s: %d bytes but shape %r %s needs %d" % (
                    e.path, e.nbytes, e.shape, e.dtype, e.numel * e.itemsize))
        total += e.nbytes

    # every file: existence, size, SHA-256
    checked = 0
    for e in entries:
        try:
            path = os.path.join(root, gio.manifest_relpath(e.path))
        except gio.GoldenError as ex:
            bad(str(ex))
            continue
        if not os.path.isfile(path):
            bad("%s: file missing" % e.path)
            continue
        size = os.path.getsize(path)
        if size != e.nbytes:
            bad("%s: size %d, manifest says %d" % (e.path, size, e.nbytes))
            continue
        got = gio.sha256_file(path)
        if got != e.sha256:
            bad("%s: sha256 %s, manifest says %s" % (e.path, got, e.sha256))
            continue
        checked += 1
    say("files with matching size and SHA-256: %d/%d (%.1f MB listed)" % (checked, n, total / 1e6))

    # cross-links inside the manifest
    by_key = {e.key(): e for e in entries}
    by_path = {e.path: e for e in entries}
    heads = 0
    for model, minfo in sorted(manifest.get("models", {}).items()):
        for _, h in sorted(minfo.get("heads", {}).items()):
            for case, sha in sorted(h.get("bundle_golden_sha256", {}).items()):
                ent = by_key.get(("node_output", model, case, h["node"]))
                heads += 1
                if ent is None:
                    bad("head %s/%s/%s has no manifest entry" % (model, case, h["node"]))
                elif ent.sha256 != sha:
                    bad("head %s/%s/%s: file SHA-256 differs from the bundle record" % (model, case, h["node"]))
    say("head tensors tied to the bundle record: %d" % heads)
    chain_ent = by_key.get(("chain", "coarse", "warm_chain", None))
    if chain_ent is not None:
        try:
            chain = json.loads(open(os.path.join(root, gio.manifest_relpath(chain_ent.path)), "rb").read().decode("utf-8"))
            frames = chain["frames"]
            for fr in frames:
                for k in ("input", "state_in", "state_out"):
                    if fr.get(k) is not None and fr[k] not in by_path:
                        bad("chain.json frame %s names %s, not in the manifest" % (fr["frame"], fr[k]))
            s_out = by_path.get(frames[0]["state_out"])
            s_in = by_path.get(frames[1]["state_in"])
            if s_out is None or s_in is None or s_out.sha256 != s_in.sha256:
                bad("warm chain: frame 1 state_in is not frame 0 state_out")
            else:
                say("warm chain: frame 1 state_in == frame 0 state_out (SHA-256 %s)" % s_in.sha256[:16])
        except (OSError, ValueError, KeyError, IndexError, TypeError) as ex:
            bad("chain.json unusable: %s" % ex)
    else:
        bad("manifest has no warm-chain entry")

    # files that exist but are not in the manifest
    listed = set()
    for e in entries:
        try:
            listed.add(os.path.normpath(gio.manifest_relpath(e.path)))
        except gio.GoldenError:
            pass                                  # already reported as an unsafe path above
    extra = []
    for d, dirs, files in os.walk(root):
        dirs[:] = [x for x in dirs if not x.startswith(".")]
        for fn in files:
            rel = os.path.relpath(os.path.join(d, fn), root)
            if fn.startswith(".") or rel == gio.MANIFEST_NAME:
                continue
            if os.path.normpath(rel) not in listed:
                extra.append(rel)
    if extra:
        say("NOTE: %d file(s) in the golden directory are not in the manifest and were ignored: %s"
            % (len(extra), ", ".join(sorted(extra)[:MAX_LISTED])))

    if problems:
        for p in problems[:MAX_LISTED]:
            say("FAIL: %s" % p)
        if len(problems) > MAX_LISTED:
            say("FAIL: ... %d more" % (len(problems) - MAX_LISTED))
        say("GOLDEN FAIL files=%d problems=%d" % (n, len(problems)))
        return 1
    say("GOLDEN PASS files=%d" % n)
    return 0


# -------------------------------------------------------------------- selftest
def _selftest():
    errors = 0
    checks = 0
    tmp = tempfile.mkdtemp(prefix="check_golden_selftest_")

    def expect(name, rc_want, text_want, **kw):
        nonlocal errors, checks
        lines = []
        rc = check(say=lines.append, **kw)
        out = "\n".join(lines)
        checks += 1
        ok = rc == rc_want and (text_want in out) and (lines[-1].startswith(
            {0: "GOLDEN PASS", 1: "GOLDEN FAIL", 3: "BLOCKED"}[rc_want]))
        if not ok:
            errors += 1
            print("  FAIL: %s: rc=%d (want %d), wanted %r in:\n%s" % (name, rc, rc_want, text_want, out))
        return out

    try:
        def fresh(tag):
            root = os.path.join(tmp, tag, "golden")
            man = gio.build_synthetic_golden(root)
            nfiles = len(json.load(open(man))["files"])
            return root, man, nfiles

        def rewrite(man, fn):
            """Edit the manifest in place (the synthetic package copy is the directory copy)."""
            m = json.load(open(man))
            fn(m)
            json.dump(m, open(man, "w"), sort_keys=True)

        root, man, nf = fresh("clean")
        expect("clean tree", 0, "GOLDEN PASS files=%d" % nf, golden=root, pkg_manifest=man,
               expect_files=nf, check_pin=False)
        expect("wrong expected file count", 1, "manifest lists %d files, expected %d" % (nf, nf + 1),
               golden=root, pkg_manifest=man, expect_files=nf + 1, check_pin=False)
        expect("directory not found", 3, "BLOCKED: golden directory not found",
               golden=os.path.join(tmp, "absent"), pkg_manifest=man, expect_files=nf, check_pin=False)

        # extra unlisted files and Finder litter are not failures
        with open(os.path.join(root, "unlisted.bin"), "wb") as f:
            f.write(b"x")
        with open(os.path.join(root, ".DS_Store"), "wb") as f:
            f.write(b"x")
        out = expect("unlisted file is only a note", 0, "1 file(s) in the golden directory are not in the manifest",
                     golden=root, pkg_manifest=man, expect_files=nf, check_pin=False)
        checks += 1
        if ".DS_Store" in out:
            errors += 1
            print("  FAIL: .DS_Store must be ignored")
        os.remove(os.path.join(root, "unlisted.bin"))

        # content mutations: one flipped bit, truncation, deletion
        victim = os.path.join(root, "coarse", "case00", "000_a.s8")
        raw = open(victim, "rb").read()
        with open(victim, "wb") as f:
            f.write(bytes([raw[0] ^ 0x80]) + raw[1:])
        expect("flipped bit", 1, "000_a.s8: sha256", golden=root, pkg_manifest=man,
               expect_files=nf, check_pin=False)
        with open(victim, "wb") as f:
            f.write(raw[:-1])
        expect("truncated file", 1, "000_a.s8: size", golden=root, pkg_manifest=man,
               expect_files=nf, check_pin=False)
        os.remove(victim)
        expect("missing file", 1, "000_a.s8: file missing", golden=root, pkg_manifest=man,
               expect_files=nf, check_pin=False)

        # manifest mutations
        root, man, nf = fresh("manifest_differs")
        other = os.path.join(tmp, "manifest_differs", "package_manifest.json")
        json.dump(dict(json.load(open(man)), scope="CHANGED"), open(other, "w"), sort_keys=True)
        expect("package manifest differs from the directory copy", 1,
               "manifest SHA-256 differs", golden=root, pkg_manifest=other, expect_files=nf,
               check_pin=False)

        root, man, nf = fresh("pin")
        pin = os.path.join(os.path.dirname(man), "SHA256SUMS.txt")
        with open(pin, "w") as f:
            f.write("%s  ./%s\n" % (hashlib.sha256(open(man, "rb").read()).hexdigest(), gio.MANIFEST_NAME))
        expect("pin matches", 0, "pin (SHA256SUMS.txt): MATCH", golden=root, pkg_manifest=man,
               expect_files=nf)
        with open(pin, "w") as f:
            f.write("%s  ./%s\n" % ("0" * 64, gio.MANIFEST_NAME))
        expect("pin mismatch", 1, "does not match its pin", golden=root, pkg_manifest=man,
               expect_files=nf)
        os.remove(pin)

        def mutate_case(tag, want, fn, label):
            r, m, n = fresh(tag)
            rewrite(m, fn)
            expect(label, 1, want, golden=r, pkg_manifest=m, expect_files=n, check_pin=False)

        def dup(m):
            m["files"].append(dict(m["files"][0]))
        mutate_case("dup", "duplicate manifest entry", dup, "duplicate entry")

        def bad_size(m):
            for e in m["files"]:
                if e["kind"] == "node_output":
                    e["bytes"] += 1
                    break
        mutate_case("size", "but shape", bad_size, "bytes inconsistent with shape*itemsize")

        def bad_dtype(m):
            for e in m["files"]:
                if e["kind"] == "node_output":
                    e["dtype"] = "<f4"
                    break
        mutate_case("dtype", "unsupported dtype", bad_dtype, "unsupported dtype")

        def bad_kind(m):
            m["files"][0]["kind"] = "mystery"
        mutate_case("kind", "unknown kind", bad_kind, "unknown kind")

        def unsafe(m):
            m["files"][0]["path"] = "golden/../escape.bin"
        mutate_case("unsafe", "unsafe manifest path", unsafe, "path traversal")

        def head_tie(m):
            m["models"]["coarse"]["heads"]["b"]["bundle_golden_sha256"]["case01"] = "0" * 64
        mutate_case("head", "differs from the bundle record", head_tie, "head SHA tie")

        def chain_break(m):
            for e in m["files"]:
                if e["kind"] == "state_in":
                    e["sha256"] = "1" * 64
        mutate_case("chain", "frame 1 state_in is not frame 0 state_out", chain_break, "warm chain tie")
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print("CHECK_GOLDEN selftest: %s checks=%d errors=%d" % ("PASS" if errors == 0 else "FAIL", checks, errors))
    return 0 if errors == 0 else 1


def main(argv):
    ap = argparse.ArgumentParser(prog="check_golden.py", description=__doc__.split("\n\n")[0])
    ap.add_argument("--golden", default=None, help="golden directory (default $EITS_GOLDEN)")
    ap.add_argument("--manifest", default=None, help="package manifest (default src/model/golden_manifest.json)")
    ap.add_argument("--expect-files", type=int, default=gio.EXPECTED_FILES,
                    help="number of files the manifest must list (default %(default)s)")
    ap.add_argument("--selftest", action="store_true", help="mutation tests on a synthetic golden tree")
    a = ap.parse_args(argv)
    if a.selftest:
        return _selftest()
    # a custom manifest is not the pinned package copy, so the pin check is skipped for it
    return check(a.golden, a.manifest, a.expect_files, check_pin=a.manifest is None)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
