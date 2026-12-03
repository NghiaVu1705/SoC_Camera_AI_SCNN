#!/usr/bin/env python3
"""mem_inventory.py - memory inventory of one ASIC tier (evidence for the
memory-strategy decision, T3).

Runs Yosys on the tier closure (proc + flatten + memory_collect), reads the
$mem_v2 cells out of the JSON netlist and reports every storage array with its
width/depth/bit count, grouped by hierarchy and by primitive (asic_dpb /
asic_sp / inferred RTL array).

  python3 scripts/mem_inventory.py --design tier4_engine [--top MODULE]

Writes RTL/reports/<design>_mem_inventory.json and .tsv and prints a summary,
including the hypothetical fakeram7_256x32 (8192 bit) macro count for the total.
"""
import argparse
import collections
import json
import os
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def tier_top(design):
    cfg = ROOT / "designs" / design / "config.mk"
    for line in cfg.read_text().splitlines():
        m = re.match(r"\s*export\s+DESIGN_NAME\s*=\s*(\S+)", line)
        if m:
            return m.group(1)
    raise SystemExit(f"DESIGN_NAME not found in {cfg}")


def tier_defines(design):
    """-D flags from the tier config (the ASIC memory depth knobs)."""
    cfg = ROOT / "designs" / design / "config.mk"
    out = []
    for line in cfg.read_text().splitlines():
        m = re.match(r"\s*export\s+VERILOG_DEFINES\s*=\s*(.+)$", line)
        if m:
            out += m.group(1).split()
    return out


def tier_files(design):
    cl = ROOT / "RTL" / "closure" / (design + ".f")
    if cl.is_file():
        names = [x.strip() for x in cl.read_text().splitlines()
                 if x.strip() and not x.startswith("#")]
    else:
        names = [p.name for p in sorted((ROOT / "RTL" / "asic").glob("*.v"))
                 if not re.search(r" [0-9]+\.v$", p.name)]
    return [ROOT / "RTL" / "asic" / n for n in names]


def yosys_val(x):
    if isinstance(x, int):
        return x
    if isinstance(x, str) and x and set(x) <= set("01"):
        return int(x, 2)
    return None


def classify(name):
    low = name.lower()
    if "asic_dpb" in low or "u_source_dpb" in low or "_dpb" in low or "dpb." in low:
        return "asic_dpb (dual-port BSRAM model)"
    if "asic_sp" in low or "u_weight_sp" in low or "_sp." in low:
        return "asic_sp (single-port BSRAM model)"
    return "inferred RTL array"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--design", required=True)
    ap.add_argument("--top", default="")
    ap.add_argument("--keep-json", default="")
    args = ap.parse_args()

    top = args.top or tier_top(args.design)
    files = tier_files(args.design)
    defines = tier_defines(args.design)
    outdir = ROOT / "RTL" / "reports"
    outdir.mkdir(parents=True, exist_ok=True)

    tmp_json = args.keep_json or os.path.join(tempfile.gettempdir(), f"mem_{args.design}.json")
    dflags = " ".join(defines)
    # run inside RTL/asic with bare file names: the project path contains spaces
    script = (f"read_verilog -sv {dflags} " + " ".join(f.name for f in files) + "; "
              f"hierarchy -check -top {top}; proc; flatten; opt_clean; memory_collect; "
              f"json -o {tmp_json}")
    print(f"[MEM] yosys top={top} files={len(files)} defines='{dflags}'")
    r = subprocess.run(["yosys", "-p", script], capture_output=True, text=True,
                       cwd=str(ROOT / "RTL" / "asic"))
    log = outdir / f"{args.design}_mem_yosys.log"
    log.write_text(r.stdout + r.stderr)
    if r.returncode != 0:
        print(f"[MEM] yosys FAILED, see {log}", file=sys.stderr)
        print("\n".join((r.stderr or r.stdout).splitlines()[-15:]), file=sys.stderr)
        return 1

    d = json.load(open(tmp_json))
    rows = []
    for mname, mod in d.get("modules", {}).items():
        for cname, cell in mod.get("cells", {}).items():
            if cell.get("type") != "$mem_v2":
                continue
            p = cell.get("parameters", {})
            size = yosys_val(p.get("SIZE"))
            width = yosys_val(p.get("WIDTH"))
            if not size or not width:
                continue
            rows.append({
                "hier": cname.lstrip("\\"),
                "kind": classify(cname),
                "width": width,
                "depth": size,
                "bits": width * size,
                "has_init": "INIT" in p,
            })

    total = sum(r["bits"] for r in rows)
    by_kind = collections.Counter()
    bits_by_kind = collections.Counter()
    for r in rows:
        by_kind[r["kind"]] += 1
        bits_by_kind[r["kind"]] += r["bits"]

    summary = {
        "design": args.design,
        "top": top,
        "files": [f.name for f in files],
        "verilog_defines": defines,
        "memories": len(rows),
        "total_bits": total,
        "total_kib": round(total / 8 / 1024, 1),
        "by_kind": {k: {"count": by_kind[k], "bits": bits_by_kind[k]} for k in by_kind},
        "fakeram7_256x32_equivalents": int((total + 8191) // 8192),
        "largest": sorted(rows, key=lambda r: -r["bits"])[:20],
        "arrays": sorted(rows, key=lambda r: -r["bits"]),
    }
    (outdir / f"{args.design}_mem_inventory.json").write_text(json.dumps(summary, indent=2))
    with open(outdir / f"{args.design}_mem_inventory.tsv", "w") as f:
        f.write("hier\tkind\twidth\tdepth\tbits\n")
        for r in summary["arrays"]:
            f.write(f"{r['hier']}\t{r['kind']}\t{r['width']}\t{r['depth']}\t{r['bits']}\n")

    print(f"[MEM] {args.design}: {len(rows)} arrays, {total} bits ({total/8/1024:.1f} KiB)")
    for k in sorted(by_kind, key=lambda x: -bits_by_kind[x]):
        print(f"       {k:34s} {by_kind[k]:5d} arrays  {bits_by_kind[k]:10d} bits")
    print(f"[MEM] ~{summary['fakeram7_256x32_equivalents']} x fakeram7_256x32 (8192 bit) macro equivalents")
    print(f"[MEM] -> {outdir/('' + args.design + '_mem_inventory.json')}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
