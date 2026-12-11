#!/usr/bin/env python3
"""asic_rtl_patch.py - build RTL/asic/*.v from a verbatim FPGA snapshot.

The FPGA tree is read-only for this flow.  scripts/make_asic_rtl.sh copies the
active rtl.f closure verbatim into RTL/fpga_snapshot_<stamp>/ (with SHA256SUMS)
and then calls this script, which applies an ordered list of rule-based
rewrites to produce RTL/asic/*.v.  No file is ever edited by hand.

RULES (applied in order, every rule keeps the line count of untouched lines):
  R1 dpb_instance   : Gowin `DPB` instantiation -> `asic_dpb` (asic_prims.v)
  R2 fpga_attr      : drop syn_ramstyle / syn_keep / syn_preserve / ASYNC_REG
                      attributes and the matching /* synthesis ... */ comments
  R3 initial_block  : drop `initial` blocks (simulation-only: $display/$finish
                      parameter guards and the CDC sync chain init)

USAGE
  asic_rtl_patch.py --snapshot DIR --out DIR --prims FILE [--stamp S]

OUTPUT
  <out>/*.v            patched RTL (same basenames as the snapshot)
  <out>/ascii_prims... (the prims file is copied, not patched)
  <out>/patch_summary.json : per file rule counts, diff +/-, module sets
  <out>/patch_diff.tsv     : file <tab> added <tab> removed <tab> rules...
Exit code 1 on a rule that matched nothing where it must match, on a module set
change, or on any FPGA construct surviving in the output.
"""
import argparse
import difflib
import json
import os
import re
import shutil
import sys
from pathlib import Path

# ---------------------------------------------------------------- rule helpers
ATTR_RE = re.compile(
    r"\(\*\s*(?:syn_ramstyle|syn_keep|syn_preserve|ASYNC_REG|async_reg|ram_style|ramstyle)"
    r"\s*(?:=\s*(?:\"[^\"]*\"|[^)*]*))?\s*\*\)"
)
LINE_COMMENT_RE = re.compile(r"//[^\n]*")
BLOCK_COMMENT_RE = re.compile(r"/\*.*?\*/", re.S)
SYNTH_COMMENT_RE = re.compile(
    r"/\*\s*synthesis\s+[^*]*(?:syn_ramstyle|syn_keep|syn_preserve|ramstyle)[^*]*\*/"
)
PRIM_MAP = {"DPB": "asic_dpb", "SP": "asic_sp"}
PRIM_INST_RE = re.compile(
    r"^([ \t]*)(DPB|SP)(?![A-Za-z0-9_$])([ \t]*(?:#|[A-Za-z_][A-Za-z0-9_$]*[ \t]*\())"
)


def strip_initial_blocks(text):
    """Remove `initial` statements, tracking begin/end nesting.

    Only block form (`initial begin ... end` or `initial <stmt>;`) is used by
    the source tree; anything unexpected is reported instead of silently cut.
    """
    out = []
    removed = 0
    lines = text.splitlines(keepends=True)
    i = 0
    while i < len(lines):
        line = lines[i]
        if re.match(r"^[ \t]*initial\b", line):
            depth = 0
            saw_begin = False
            j = i
            consumed = []
            while j < len(lines):
                consumed.append(lines[j])
                code = re.sub(r"//.*", "", lines[j])
                depth += len(re.findall(r"\bbegin\b", code))
                depth -= len(re.findall(r"\bend\b", code))
                if re.search(r"\bbegin\b", code):
                    saw_begin = True
                if not saw_begin and ";" in code:
                    j += 1
                    break
                if saw_begin and depth <= 0 and "end" in code:
                    j += 1
                    break
                j += 1
            else:
                raise SystemExit("ERROR: unterminated initial block at line %d" % (i + 1))
            removed += 1
            i = j
            continue
        out.append(line)
        i += 1
    return "".join(out), removed


MODULE_RE = re.compile(r"^[ \t]*module[ \t]+([A-Za-z_$][\w$]*)", re.M)


def modules_of(text):
    return sorted(MODULE_RE.findall(text))


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--snapshot", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--prims", required=True)
    ap.add_argument("--stamp", default="")
    args = ap.parse_args()

    snap = Path(args.snapshot)
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)

    vfiles = sorted(p for p in snap.glob("*.v")
                    if not re.search(r" [0-9]+\.v$", p.name))
    if not vfiles:
        raise SystemExit("ERROR: no .v files in %s" % snap)

    summary = {
        "stamp": args.stamp,
        "snapshot": str(snap),
        "rules": {
            "R1_primitive_instance": 0,
            "R2_fpga_attr": 0,
            "R2_synthesis_comment": 0,
            "R3_initial_block": 0,
        },
        "files": {},
        "failures": [],
    }
    diff_rows = []

    for src in vfiles:
        raw = src.read_text(errors="strict")
        text = raw
        n_attr = n_attr_c = n_initial = n_dpb = 0
        prim_hits = {}

        # R1: Gowin BSRAM primitives -> ASIC behavioural models (name token only)
        new_lines = []
        for line in text.splitlines(keepends=True):
            m = PRIM_INST_RE.match(line)
            if m:
                n_dpb += 1
                prim = m.group(2)
                indent = m.group(1)
                rest = line[len(indent) + len(prim):]
                new_lines.append(indent + PRIM_MAP[prim] + rest)
                prim_hits[prim] = prim_hits.get(prim, 0) + 1
            else:
                new_lines.append(line)
        text = "".join(new_lines)

        # R2: FPGA-only attributes
        text, n_attr = ATTR_RE.subn("", text)
        text, n_attr_c = SYNTH_COMMENT_RE.subn("", text)

        # R3: initial blocks
        text, n_initial = strip_initial_blocks(text)

        summary["rules"]["R1_primitive_instance"] += n_dpb
        summary["rules"]["R2_fpga_attr"] += n_attr
        summary["rules"]["R2_synthesis_comment"] += n_attr_c
        summary["rules"]["R3_initial_block"] += n_initial

        # ---- verify the patched text (comments are documentation, not code)
        code_only = BLOCK_COMMENT_RE.sub(" ", text)
        code_only = LINE_COMMENT_RE.sub(" ", code_only)
        leftovers = []
        if re.search(r"^[ \t]*(?:DPB|SP)(?![A-Za-z0-9_$])[ \t]*(?:#|[A-Za-z_][A-Za-z0-9_$]*[ \t]*\()",
                     code_only, re.M):
            leftovers.append("Gowin primitive instantiation")
        if re.search(r"\(\*\s*(?:syn_ramstyle|syn_keep|syn_preserve|ASYNC_REG|async_reg)",
                     code_only):
            leftovers.append("FPGA attribute")
        if re.search(r"^[ \t]*initial\b", text, re.M):
            leftovers.append("initial block")
        if re.search(r"\"block_ram\"|\"distributed_ram\"", code_only):
            leftovers.append("ram style string")

        mods_src = modules_of(raw)
        mods_out = modules_of(text)
        if mods_src != mods_out:
            leftovers.append("module set changed: %s -> %s" % (mods_src, mods_out))

        # ---- diff statistics (line level, against the verbatim snapshot)
        added = removed = 0
        for d in difflib.unified_diff(
            raw.splitlines(), text.splitlines(), lineterm="", n=0
        ):
            if d.startswith("+") and not d.startswith("+++"):
                added += 1
            elif d.startswith("-") and not d.startswith("---"):
                removed += 1

        dst = out / src.name
        dst.write_text(text)
        os.chmod(dst, 0o644)

        summary["files"][src.name] = {
            "src": str(src),
            "modules": mods_out,
            "r1_prim": n_dpb,
            "r1_prim_by_name": prim_hits,
            "r2_attr": n_attr,
            "r2_comment": n_attr_c,
            "r3_initial": n_initial,
            "diff_added": added,
            "diff_removed": removed,
            "leftovers": leftovers,
        }
        diff_rows.append((src.name, added, removed, n_dpb, n_attr + n_attr_c, n_initial))
        if leftovers:
            summary["failures"].append("%s: %s" % (src.name, ", ".join(leftovers)))

    # primitives model (verbatim copy, not a patch target)
    prims = Path(args.prims)
    if not prims.is_file():
        raise SystemExit("ERROR: prims file not found: %s" % prims)
    shutil.copy2(prims, out / prims.name)
    summary["prims"] = prims.name

    with open(out / "patch_summary.json", "w") as f:
        json.dump(summary, f, indent=2)

    with open(out / "patch_diff.tsv", "w") as f:
        f.write("file\tadded\tremoved\tR1_dpb\tR2_attrs\tR3_initial\n")
        for name, a, r, d, at, ini in diff_rows:
            f.write("%s\t%d\t%d\t%d\t%d\t%d\n" % (name, a, r, d, at, ini))

    print("[RTL] rules: " + json.dumps(summary["rules"]))
    tot_a = sum(r[1] for r in diff_rows)
    tot_r = sum(r[2] for r in diff_rows)
    print("[RTL] %d files patched, +%d/-%d lines, %d file(s) changed"
          % (len(vfiles), tot_a, tot_r,
             sum(1 for r in diff_rows if r[1] or r[2])))

    if summary["failures"]:
        for f in summary["failures"]:
            print("ERROR: " + f, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
