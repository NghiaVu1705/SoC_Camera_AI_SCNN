#!/usr/bin/env python3
"""collect_report.py - per-tier ASIC metric collector for the EyeInTheSky ASIC port.

The numbers come from OpenROAD's own structured metric dumps
(logs/<platform>/<top>/<variant>/<stage>.json, written by ORFS report_metrics)
and from the raw text reports; nothing is hardcoded and no default value is
invented.  Missing data is reported as null / "n/a" with the reason.

UNITS: the ASAP7 NLDM liberty files declare `time_unit : "1ps"`, so every time
number OpenROAD prints/writes for this platform is in picoseconds.  The clock
period handed in with --period-ps is in ps as well.  Derived values:
    achievable_period_ps = period_ps - wns_ps        (wns < 0 => slower design)
    fmax_from_wns_mhz    = 1e6 / achievable_period_ps
    fmax_reported_mhz    = ORFS finish__timing__fmax  (1 / report_clock_min_period)

Large artefacts (gds/odb/def/spef) are NOT copied into the iCloud report
directory: their absolute path, size and SHA-256 are recorded instead.

usage:
  collect_report.py --flow <ORFS flow dir> --report <out dir> --design <tier>
                    --top <module> [--platform asap7] [--variant base]
                    --period-ps 2000 [--stage-csv <csv>] [--copy-max-mb 2.0]
"""
import argparse
import csv
import hashlib
import json
import os
import re
import shutil
from datetime import datetime
from pathlib import Path

FLOW_ORDER = [
    "synth", "floorplan", "macroplace", "place", "globalplace", "detailedplace",
    "cts", "globalroute", "detailedroute", "finish",
]
TEXT_EXT = {".rpt", ".log", ".txt", ".csv", ".sdc", ".v", ".def", ".spef", ".json"}
IMG_EXT = {".webp", ".png", ".svg", ".jpg"}


# --------------------------------------------------------------------------- utl
def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def num(x):
    try:
        return float(x)
    except (TypeError, ValueError):
        return None


def stage_sort_key(name):
    m = re.match(r"(\d+)", name)
    return (int(m.group(1)) if m else 99, name)


def load_stage_metrics(logs_dir):
    """Merge every <stage>.json (OpenROAD utl metrics). Returns (merged, by_stage).

    merged[suffix] = value from the deepest stage that wrote that suffix.
    by_stage[stage][suffix] = value.
    """
    by_stage = {}
    merged = {}
    if not logs_dir.is_dir():
        return merged, by_stage
    for jf in sorted(logs_dir.glob("*.json"), key=lambda p: stage_sort_key(p.name)):
        try:
            data = json.load(open(jf))
        except Exception:
            continue
        if not isinstance(data, dict):
            continue
        stage = re.sub(r"^\d+_", "", jf.stem)
        bucket = {}
        for k, v in data.items():
            if not isinstance(k, str):
                continue
            if "__" in k:
                prefix, suffix = k.split("__", 1)
                bucket[suffix] = v
                merged[suffix] = v          # deepest wins (files are in flow order)
        by_stage[stage] = bucket
    return merged, by_stage


def parse_synth_stat(path):
    """Yosys `stat -liberty` dump written by ORFS.

    The file has one `=== <module> ===` block per surviving module plus a final
    `=== design hierarchy ===` block that repeats the *cumulative* total.  Flat
    designs have a single block.  Totals therefore come from the LAST `cells`
    line / `Chip area for top module` line, and the flip-flop count is summed
    over the per-module blocks only (the hierarchy block repeats it).
    """
    NUM = r"[-+]?\d+(?:\.\d+)?(?:[eE][-+]?\d+)?"
    out = {"cells": None, "area_um2": None, "dff": None, "seq_area_um2": None,
           "liberty_corner": None, "cell_hist": {}, "modules": []}
    if not path.is_file():
        return out
    txt = path.read_text(errors="replace")

    # split into module blocks
    blocks = []
    cur_name, cur_lines = None, []
    for line in txt.splitlines():
        m = re.match(r"^=== (.*) ===\s*$", line)
        if m:
            if cur_name is not None:
                blocks.append((cur_name, cur_lines))
            cur_name, cur_lines = m.group(1), []
        elif cur_name is not None:
            cur_lines.append(line)
    if cur_name is not None:
        blocks.append((cur_name, cur_lines))

    tot_cells = tot_area = None
    dff = 0
    dff_area = 0.0
    seq_total = None
    for name, lines in blocks:
        body = "\n".join(lines)
        m = re.search(r"^\s*(\d+)\s+(" + NUM + r")\s+cells\s*$", body, re.M)
        if m:
            tot_cells = int(m.group(1))
            tot_area = float(m.group(2))
            out["modules"].append({"module": name, "cells": int(m.group(1)),
                                   "area_um2": float(m.group(2))})
        if name != "design hierarchy":
            for line in lines:
                mm = re.match(r"^\s*(\d+)\s+(" + NUM + r")\s+(\S*DFF\S*)\s*$", line)
                if mm:
                    dff += int(mm.group(1))
                    dff_area += float(mm.group(2))
                    out["cell_hist"][mm.group(3)] = out["cell_hist"].get(mm.group(3), 0) + int(mm.group(1))
                mc = re.match(r"^\s*(\d+)\s+(" + NUM + r")\s+(\S+ASAP7_75t_R)\s*$", line)
                if mc:
                    out["cell_hist"].setdefault(mc.group(3), int(mc.group(1)))
        ms = re.search(r"of which used for sequential elements:\s*(" + NUM + r")", body)
        if ms:
            seq_total = float(ms.group(1))

    m = re.search(r"Chip area for top module '[^']*':\s*(" + NUM + r")", txt)
    if m:
        tot_area = float(m.group(1))
    else:
        m = re.findall(r"Chip area for module '[^']*':\s*(" + NUM + r")", txt)
        if m:
            tot_area = float(m[-1])
    out["cells"] = tot_cells
    out["area_um2"] = tot_area
    out["dff"] = dff or None
    out["seq_area_um2"] = round(seq_total if seq_total is not None else dff_area, 4) or None

    libs = re.findall(r"platforms/asap7/lib/NLDM/(\S+?\.lib(?:\.gz)?)", txt)
    if libs:
        corner = "FF" if any("_FF_" in x for x in libs) else (
            "SS" if any("_SS_" in x for x in libs) else
            ("TT" if any("_TT_" in x for x in libs) else "?"))
        out["liberty_corner"] = corner
        out["liberty_files"] = sorted(set(libs))
    return out


def parse_route_log(path):
    out = {"vias": None, "wirelength_um": None}
    if not path.is_file():
        return out
    txt = path.read_text(errors="replace")
    m = re.search(r"Total number of vias\s*=\s*(\d+)", txt)
    if m:
        out["vias"] = int(m.group(1))
    m = re.search(r"Total wire length\s*=\s*(\d+)\s*um", txt)
    if m:
        out["wirelength_um"] = int(m.group(1))
    return out


def parse_clock_period(results_dir):
    """Period actually applied by STA: the create_clock line of 1_synth.sdc.

    results/clock_period.txt is an ORFS *input* for ABC (it may hold a stale
    default), so it is only reported as a cross-check, never as truth.
    """
    for name in ("1_synth.sdc", "6_final.sdc"):
        f = results_dir / name
        if not f.is_file():
            continue
        m = re.search(r"create_clock\s+[^\n]*-period\s+([0-9.]+)", f.read_text(errors="replace"))
        if m:
            return float(m.group(1)), name
    f = results_dir / "clock_period.txt"
    if f.is_file():
        try:
            return float(f.read_text().strip()), "clock_period.txt"
        except ValueError:
            return None, None
    return None, None


def deepest_stage(results_dir):
    checks = [
        ("gds", "6_final.gds"), ("finish", "6_final.odb"), ("route", "5_route.odb"),
        ("cts", "4_cts.odb"), ("place", "3_place.odb"),
        ("floorplan", "2_floorplan.odb"), ("synth", "1_synth.odb"),
    ]
    for name, fn in checks:
        if (results_dir / fn).exists():
            return name
    return "none"


STAGE_LOG_GLOBS = {
    "synth": ["1_*.log"],
    "floorplan": ["2_*.log"],
    "place": ["3_*.log"],
    "cts": ["4_*.log"],
    "route": ["5_*.log"],
    "gds": ["6_*.log"],
    "drc": ["6_drc.log"],
}


def orfs_stage_wall(logs_dir, stage):
    """Sum of the `NN.NN real` times of a stage's ORFS logs (None if absent).

    Used when the wrapper did not record the stage (interrupted, or the stage was
    a no-op re-run): the elapsed time still exists in the ORFS log itself.
    """
    pats = STAGE_LOG_GLOBS.get(stage, [])
    tot = 0.0
    found = False
    for pat in pats:
        for f in sorted(logs_dir.glob(pat)):
            if stage == "gds" and f.name.startswith("6_drc"):
                continue
            txt = f.read_text(errors="replace")
            m = re.findall(r"^\s*([0-9]+\.[0-9]+) real", txt, re.M)
            if m:
                tot += float(m[-1])
                found = True
    return round(tot, 1) if found else None


def read_stage_csv(path):
    rows = []
    if path and Path(path).is_file():
        with open(path) as f:
            for r in csv.DictReader(f):
                rows.append(r)
    return rows


def read_patch_summary(root, design):
    """RTL patch evidence produced by scripts/make_asic_rtl.sh."""
    out = {"rules": None, "files_changed": None, "added": None, "removed": None,
           "files": [], "snapshot": None, "diff_rows": []}
    ps = root / "RTL" / "asic" / "patch_summary.json"
    if ps.is_file():
        d = json.load(open(ps))
        out["rules"] = d.get("rules")
        out["snapshot"] = os.path.basename(d.get("snapshot", "") or "")
        files = d.get("files", {})
        out["files_changed"] = sum(1 for v in files.values()
                                   if v.get("diff_added") or v.get("diff_removed"))
        out["added"] = sum(v.get("diff_added", 0) for v in files.values())
        out["removed"] = sum(v.get("diff_removed", 0) for v in files.values())
        out["files"] = [
            {"file": k, "added": v.get("diff_added", 0),
             "removed": v.get("diff_removed", 0),
             "rules": {k2: v.get(k2, 0) for k2 in
                       ("r1_prim", "r2_attr", "r2_comment", "r3_initial")}}
            for k, v in sorted(files.items())
            if v.get("diff_added") or v.get("diff_removed")
        ]
    dt = root / "RTL" / "asic" / "patch_diff.tsv"
    if dt.is_file():
        with open(dt) as f:
            for row in csv.DictReader(f, delimiter="\t"):
                out["diff_rows"].append(row)
    return out


def tier_config(root, design):
    cfg = root / "designs" / design / "config.mk"
    out = {}
    if not cfg.is_file():
        return out
    for line in cfg.read_text().splitlines():
        m = re.match(r"\s*(?:export\s+)?([A-Z0-9_]+)\s*[:?]?=\s*(.*?)\s*$", line)
        if m and not line.lstrip().startswith("#"):
            out[m.group(1)] = m.group(2)
    return out


def closure_files(root, design):
    f = root / "RTL" / "closure" / (design + ".f")
    if not f.is_file():
        return None, None
    files = [x.strip() for x in f.read_text().splitlines()
             if x.strip() and not x.startswith("#")]
    lines = sum(1 for x in f.read_text().splitlines()
                if x.startswith("#") and "modules:" in x)
    return files, (f.read_text().splitlines()[1] if lines else None)


def take_metric(merged, *names):
    for n in names:
        if n in merged and merged[n] is not None:
            return merged[n]
    return None


def fmt(v, unit="", nd=3):
    if v is None:
        return "n/a"
    if isinstance(v, float):
        s = f"{v:,.{nd}f}"
        return s + ((" " + unit) if unit else "")
    return f"{v:,}" + ((" " + unit) if unit else "")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--flow", required=True)
    ap.add_argument("--report", required=True)
    ap.add_argument("--design", required=True)
    ap.add_argument("--top", required=True)
    ap.add_argument("--platform", default="asap7")
    ap.add_argument("--variant", default="base")
    ap.add_argument("--period-ps", type=float, required=True)
    ap.add_argument("--stage-csv", default="")
    ap.add_argument("--copy-max-mb", type=float, default=2.0)
    args = ap.parse_args()

    flow = Path(args.flow).resolve()
    report = Path(args.report).resolve()
    root = Path(__file__).resolve().parent.parent
    design, top, plat, variant = args.design, args.top, args.platform, args.variant
    period = args.period_ps

    results_dir = flow / "results" / plat / top / variant
    reports_dir = flow / "reports" / plat / top / variant
    logs_dir = flow / "logs" / plat / top / variant
    raw_dir = report / "raw_reports"
    report.mkdir(parents=True, exist_ok=True)
    raw_dir.mkdir(parents=True, exist_ok=True)

    print(f"[INFO] {design}: top={top} platform={plat} variant={variant} period={period:g} ps")
    print(f"[INFO] flow={flow}")

    merged, by_stage = load_stage_metrics(logs_dir)
    if not merged:
        print(f"[WARN] no stage metrics found in {logs_dir}")

    # ---- timing -----------------------------------------------------------
    wns = num(take_metric(merged, "timing__setup__ws"))
    tns = num(take_metric(merged, "timing__setup__tns"))
    hold_ws = num(take_metric(merged, "timing__hold__ws"))
    hold_tns = num(take_metric(merged, "timing__hold__tns"))
    fmax_orfs = num(take_metric(merged, "timing__fmax"))
    setup_viol = take_metric(merged, "timing__drv__setup_violation_count")
    hold_viol = take_metric(merged, "timing__drv__hold_violation_count")
    skew_setup = num(take_metric(merged, "clock__skew__setup"))
    skew_hold = num(take_metric(merged, "clock__skew__hold"))

    ach_period = (period - wns) if wns is not None else None
    fmax_from_wns = (1e6 / ach_period) if (ach_period and ach_period > 0) else None

    # ---- area / cells -----------------------------------------------------
    inst_area = num(take_metric(merged, "design__instance__area"))
    inst_area_std = num(take_metric(merged, "design__instance__area__stdcell"))
    core_area = num(take_metric(merged, "design__core__area"))
    die_area = num(take_metric(merged, "design__die__area"))
    util = num(take_metric(merged, "design__instance__utilization"))
    util_std = num(take_metric(merged, "design__instance__utilization__stdcell"))
    n_inst = take_metric(merged, "design__instance__count")
    n_std = take_metric(merged, "design__instance__count__stdcell")
    n_macros = take_metric(merged, "design__instance__count__macros")
    n_io = take_metric(merged, "design__io")
    classes = {}
    for k, v in merged.items():
        m = re.match(r"design__instance__count__class:(.+)$", k)
        if m:
            classes[m.group(1)] = v

    # ---- power ------------------------------------------------------------
    p_int = num(take_metric(merged, "power__internal__total"))
    p_sw = num(take_metric(merged, "power__switching__total"))
    p_leak = num(take_metric(merged, "power__leakage__total"))
    p_tot = num(take_metric(merged, "power__total"))

    # ---- routing / drc ----------------------------------------------------
    drc = take_metric(merged, "route__drc_errors")
    wl = num(take_metric(merged, "route__wirelength"))
    ant_nets = take_metric(merged, "antenna__violating__nets")
    ant_pins = take_metric(merged, "antenna__violating__pins")
    route_log = parse_route_log(logs_dir / "5_2_route.log")
    if wl is None:
        wl = route_log["wirelength_um"]
    klayout_drc = None
    klayout_drc_file = reports_dir / "6_drc_count.rpt"
    if klayout_drc_file.is_file():
        try:
            klayout_drc = int(klayout_drc_file.read_text().strip().splitlines()[0])
        except (ValueError, IndexError):
            klayout_drc = None
    drc_rpt = reports_dir / "5_route_drc.rpt"
    drc_rpt_lines = None
    if drc_rpt.is_file():
        drc_rpt_lines = sum(1 for _ in open(drc_rpt, errors="replace"))
        if drc_rpt_lines == 0:
            drc_rpt_lines = 0

    # ---- synthesis / corner / units ---------------------------------------
    synth = parse_synth_stat(reports_dir / "synth_stat.txt")
    applied_period, applied_period_src = parse_clock_period(results_dir)

    # ---- stage timing -----------------------------------------------------
    stage_rows = read_stage_csv(args.stage_csv)
    deepest = deepest_stage(results_dir)

    # ---- measured Fmax sweep (scripts/fmax_sweep.sh) -----------------------
    sweep = None
    sweep_p = report / "fmax_sweep.json"
    if sweep_p.is_file():
        try:
            sweep = json.load(open(sweep_p))
        except Exception:
            sweep = None

    # ---- memory inventory (scripts/mem_inventory.py) -----------------------
    mem = None
    mem_p = root / "RTL" / "reports" / (design + "_mem_inventory.json")
    if mem_p.is_file():
        try:
            mem = json.load(open(mem_p))
        except Exception:
            mem = None

    # ---- RTL / config evidence -------------------------------------------
    cfg = tier_config(root, design)
    patch = read_patch_summary(root, design)
    cl_files, cl_note = closure_files(root, design)

    # ---- artefacts: copy small text/images, hash the big ones -------------
    copy_limit = int(args.copy_max_mb * 1024 * 1024)
    big = []
    copied = []
    if reports_dir.is_dir():
        for f in sorted(reports_dir.iterdir()):
            if not f.is_file():
                continue
            ext = f.suffix.lower()
            if ext in {".gds", ".odb"} or f.stat().st_size > 8 * 1024 * 1024:
                big.append(f)
            elif ext in TEXT_EXT or ext in IMG_EXT:
                shutil.copy2(f, raw_dir / f.name)
                copied.append(f.name)
    for fn in ["6_final.gds", "6_final.odb", "6_final.def", "6_final.spef",
               "6_final.v", "6_final.sdc"]:
        p = results_dir / fn
        if not p.is_file():
            continue
        if p.stat().st_size <= copy_limit and p.suffix in {".v", ".sdc"}:
            shutil.copy2(p, report / (design + p.suffix))
            copied.append(design + p.suffix)
        else:
            big.append(p)
    artefacts = []
    for p in sorted(set(big)):
        artefacts.append({"file": p.name, "path": str(p), "bytes": p.stat().st_size,
                          "sha256": sha256(p)})

    # ---- verdicts ---------------------------------------------------------
    timing_ok = (wns is not None and wns >= 0)
    drc_ok = (drc == 0)
    stage_metrics_summary = []
    for st in sorted(by_stage, key=stage_sort_key):
        b = by_stage[st]
        stage_metrics_summary.append({
            "stage": st,
            "wns_ps": num(b.get("timing__setup__ws")),
            "tns_ps": num(b.get("timing__setup__tns")),
            "fmax_mhz": (b.get("timing__fmax") / 1e6) if b.get("timing__fmax") else None,
            "area_um2": num(b.get("design__instance__area")),
            "power_mw": (b.get("power__total") * 1e3) if b.get("power__total") else None,
        })

    metrics = {
        "design": design,
        "top_module": top,
        "platform": plat,
        "variant": variant,
        "technology_node": "ASAP7 7nm FinFET (ORFS platform asap7)",
        "liberty_corner": synth.get("liberty_corner"),
        "liberty_files": synth.get("liberty_files"),
        "timestamp": datetime.now().astimezone().isoformat(),
        "deepest_stage_completed": deepest,
        "time_unit": "ps",
        "clock": {
            "target_period_ps": period,
            "target_period_applied_ps": applied_period,
            "target_period_applied_source": applied_period_src,
            "target_freq_mhz": (1e6 / period) if period else None,
            "wns_ps": wns,
            "tns_ps": tns,
            "hold_wns_ps": hold_ws,
            "hold_tns_ps": hold_tns,
            "setup_violation_count": setup_viol,
            "hold_violation_count": hold_viol,
            "clock_skew_setup_ps": skew_setup,
            "clock_skew_hold_ps": skew_hold,
            "achievable_period_ps": ach_period,
            "fmax_from_wns_mhz": fmax_from_wns,
            "fmax_reported_mhz": (fmax_orfs / 1e6) if fmax_orfs else None,
            "timing_met": timing_ok,
        },
        "cells": {
            "instances_total": n_inst,
            "instances_stdcell": n_std,
            "macros": n_macros,
            "io_ports": n_io,
            "by_class": classes,
            "synth_cells": synth.get("cells"),
            "synth_area_um2": synth.get("area_um2"),
            "synth_dff": synth.get("dff"),
            "synth_seq_area_um2": synth.get("seq_area_um2"),
            "synth_cell_hist": synth.get("cell_hist"),
        },
        "area": {
            "stdcell_area_um2": inst_area if inst_area is not None else inst_area_std,
            "core_area_um2": core_area,
            "die_area_um2": die_area,
            "core_utilization_pct": (util * 100) if util is not None and util <= 1.0
                                    else (util_std * 100 if util_std is not None and util_std <= 1.0 else util),
        },
        "power": {
            "total_mw": (p_tot * 1e3) if p_tot else None,
            "internal_mw": (p_int * 1e3) if p_int else None,
            "switching_mw": (p_sw * 1e3) if p_sw else None,
            "leakage_nw": (p_leak * 1e9) if p_leak else None,
        },
        "interconnect": {
            "wirelength_um": wl,
            "klayout_drc_markers": klayout_drc,
            "vias": route_log["vias"],
            "drc_errors": drc,
            "drc_report_lines": drc_rpt_lines,
            "antenna_violating_nets": ant_nets,
            "antenna_violating_pins": ant_pins,
            "drc_clean": drc_ok,
        },
        "fmax_sweep": sweep,
        "memory_inventory": mem,
        "stages": stage_rows,
        "stage_metrics": stage_metrics_summary,
        "rtl": {
            "snapshot": patch["snapshot"],
            "closure_files": len(cl_files) if cl_files else None,
            "closure_note": cl_note,
            "patch_rules": patch["rules"],
            "files_changed": patch["files_changed"],
            "lines_added": patch["added"],
            "lines_removed": patch["removed"],
            "per_file": patch["files"],
        },
        "tier_config": cfg,
        "artefacts": artefacts,
        "copied": copied,
        "evidence": {
            "flow_metrics_dir": str(logs_dir),
            "flow_reports_dir": str(reports_dir),
            "flow_results_dir": str(results_dir),
            "stage_csv": args.stage_csv,
            "synth_stat": str(reports_dir / "synth_stat.txt"),
            "finish_report": str(reports_dir / "6_finish.rpt"),
            "drc_report": str(drc_rpt),
        },
    }
    with open(report / "metrics.json", "w") as f:
        json.dump(metrics, f, indent=2)

    # ------------------------------------------------------------------ MD
    c = metrics["clock"]
    a = metrics["area"]
    p = metrics["power"]
    i = metrics["interconnect"]
    L = []
    add = L.append
    add(f"# ASIC summary - {design} (`{top}`) on {plat}\n")
    add(f"- Generated: `{metrics['timestamp']}`")
    add(f"- Tier config: `designs/{design}/config.mk`, SDC: `designs/{design}/constraint.sdc`")
    add(f"- Clock: `core_clk` = **{period:g} ps** ({1e6/period:,.1f} MHz), I/O delay 20% of period, `rst_n` false path")
    add(f"- Liberty corner used by ORFS: **{metrics['liberty_corner'] or 'n/a'}** "
        f"(ORFS asap7 default `CORNER=BC`; see caveats)")
    add(f"- Deepest stage completed: **{deepest}**")
    add(f"- Time unit: **ps** (ASAP7 liberty `time_unit = 1ps`)\n")

    if not merged:
        add("## 0. No OpenROAD stage metrics for this tier\n")
        add("No `<stage>.json` metric dump exists, i.e. no ORFS stage completed for this tier: "
            "synthesis did not finish inside the time budget (the ORFS logs in "
            "`logs/asap7/<top>/<variant>/` are the evidence). The RTL closure, the lint result "
            "and the memory inventory below are still valid.\n")
    add("## 1. Timing (OpenROAD/OpenSTA, propagated clock)\n")
    add("| Metric | Value | Notes |")
    add("| :--- | ---: | :--- |")
    if applied_period_src and applied_period_src != "clock_period.txt":
        add(f"| Target period | {period:g} ps | `create_clock` in the flow's `{applied_period_src}` = {fmt(applied_period)} ps |")
    else:
        add(f"| Target period | {period:g} ps | from designs/{design}/config.mk; no STA stage ran, "
            f"so no generated SDC exists to cross-check |")
    add(f"| WNS (setup) | {fmt(c['wns_ps'])} ps | finish stage, `timing__setup__ws` |")
    add(f"| TNS (setup) | {fmt(c['tns_ps'])} ps | `TNS_END_PERCENT={cfg.get('TNS_END_PERCENT','-')}` |")
    add(f"| Setup violations | {fmt(c['setup_violation_count'])} | endpoints with negative slack |")
    add(f"| Hold WNS | {fmt(c['hold_wns_ps'])} ps | positive = met |")
    add(f"| Hold violations | {fmt(c['hold_violation_count'])} | |")
    add(f"| Achievable period | {fmt(c['achievable_period_ps'])} ps | target - WNS |")
    add(f"| Fmax (from WNS) | {fmt(c['fmax_from_wns_mhz'], 'MHz', 1)} | 1e6 / achievable period |")
    add(f"| Fmax (ORFS `report_clock_min_period`) | {fmt(c['fmax_reported_mhz'], 'MHz', 1)} | reg-to-reg min period, ignores I/O delays |")
    verdict = ("PASS" if timing_ok else "FAIL") if wns is not None else "n/a (no STA stage run)"
    add("\n_`Fmax (from WNS)` holds the I/O delays at the target value; the section-4 sweep "
        "scales them with the period, so its crossing is at a smaller period. Quote "
        "`period - WNS` when the I/O delay stays fixed, the sweep when it scales._\n")
    add(f"| Timing verdict | **{verdict}** at {period:g} ps | "
        f"{'WNS >= 0' if timing_ok else ('WNS < 0' if wns is not None else 'synthesis only, see section 5')} |\n")

    add("## 2. Cells and area\n")
    add("| Metric | Value |")
    add("| :--- | ---: |")
    add(f"| Instances (finish) | {fmt(n_inst)} |")
    add(f"| std cell instances | {fmt(n_std)} |")
    add(f"| macros | {fmt(n_macros)} |")
    add(f"| IO ports | {fmt(n_io)} |")
    add(f"| post-synth cells (Yosys) | {fmt(metrics['cells']['synth_cells'])} |")
    add(f"| post-synth DFF (Yosys) | {fmt(metrics['cells']['synth_dff'])} |")
    add(f"| post-synth area | {fmt(metrics['cells']['synth_area_um2'], 'um^2')} |")
    add(f"| std cell area (placed) | {fmt(a['stdcell_area_um2'], 'um^2')} |")
    add(f"| core area | {fmt(a['core_area_um2'], 'um^2')} |")
    add(f"| die area | {fmt(a['die_area_um2'], 'um^2')} |")
    add(f"| core utilization | {fmt(a['core_utilization_pct'], '%', 1)} |")
    if classes:
        add("\nInstance classes (finish):\n")
        add("| class | count |")
        add("| :--- | ---: |")
        for k in sorted(classes):
            add(f"| {k} | {classes[k]:,} |")
    add("")

    add("## 3. Power (ORFS `report_power`, default activity)\n")
    add("| Metric | Value |")
    add("| :--- | ---: |")
    add(f"| Total | {fmt(p['total_mw'], 'mW')} |")
    add(f"| Internal | {fmt(p['internal_mw'], 'mW')} |")
    add(f"| Switching | {fmt(p['switching_mw'], 'mW')} |")
    add(f"| Leakage | {fmt(p['leakage_nw'], 'nW')} |\n")

    add("## 4. Routing and DRC\n")
    add("| Metric | Value |")
    add("| :--- | ---: |")
    add(f"| Detailed-route wirelength | {fmt(i['wirelength_um'], 'um')} |")
    add(f"| Vias | {fmt(i['vias'])} |")
    add(f"| DRC errors (`detailedroute__route__drc_errors`) | {fmt(i['drc_errors'])} |")
    add(f"| KLayout DRC markers (`asap7.lydrc`, `6_drc_count.rpt`) | {fmt(i.get('klayout_drc_markers'))} |")
    add(f"| `5_route_drc.rpt` lines | {fmt(i['drc_report_lines'])} |")
    add(f"| Antenna violating nets/pins | {fmt(i['antenna_violating_nets'])} / {fmt(i['antenna_violating_pins'])} |")
    add(f"| DRC verdict | **{'CLEAN' if drc_ok else ('NOT CLEAN' if drc is not None else 'n/a (route not reached)')}** |\n")

    if sweep:
        add("### Measured Fmax (STA sweep on the routed database)\n")
        add(f"Clock period swept with the same SDC shape (I/O delay stays 20% of the period); "
            f"parasitics from `{Path(sweep.get('spef','')).name}`.\n")
        add("| period (ps) | WNS (ps) | TNS (ps) | verdict |")
        add("| ---: | ---: | ---: | :--- |")
        for k in sorted(sweep.get("sweep", {}), key=lambda x: float(x)):
            v = sweep["sweep"][k]
            w = v.get("wns_ps")
            add(f"| {float(k):.0f} | {fmt(w, '', 1)} | {fmt(v.get('tns_ps'), '', 1)} | "
                f"{'MET' if (w is not None and w >= 0) else 'violated'} |")
        if sweep.get("fmax_mhz"):
            add(f"\n**Measured Fmax = {sweep['fmax_mhz']:,.1f} MHz** "
                f"(closes at {sweep['bisection_period_ps']:.1f} ps; "
                f"{sweep.get('crossing_bracket_ps',[0,0])[0]:.1f} ps violates).\n")
    add("## 5. Stage time and memory\n")
    add("| stage | wall (s) | peak RSS (MB) | rc | WNS at stage (ps) |")
    add("| :--- | ---: | ---: | ---: | ---: |")
    # aggregate per stage: several invocations of the same stage (re-runs, retries)
    # are summed for wall time; the peak RSS is the largest of them
    agg = {}
    for r in stage_rows:
        st = r.get("stage")
        if not st:
            continue
        a = agg.setdefault(st, {"wall": 0, "peak": 0, "rcs": [], "n": 0})
        try:
            a["wall"] += int(r.get("wall_s") or 0)
            a["peak"] = max(a["peak"], int(r.get("peak_rss_mb") or 0))
        except ValueError:
            pass
        a["rcs"].append(str(r.get("rc")))
        a["n"] += 1
    for st, a in agg.items():
        wns_stage = next((x["wns_ps"] for x in stage_metrics_summary
                          if st in x["stage"]), None)
        bad = [x for x in a["rcs"] if x not in ("0", "")]
        rc = "0" if not bad else "0," + ",".join(sorted(set(bad)))
        mark = "" if not bad else " (non-zero run: see stage log)"
        if a["n"] > 1:
            mark += f" [{a['n']} invocations]"
        wall = a["wall"]
        peak = str(a["peak"]) if a["peak"] > 1 else "n/a"
        if wall < 5:
            alt = orfs_stage_wall(logs_dir, st)
            if alt:
                wall = alt
                peak = "n/a" if a["peak"] <= 1 else peak
                mark += " [time from ORFS log]"
        add(f"| {st} | {wall} | {peak} | {rc}{mark} | {fmt(wns_stage)} |")
    if not stage_rows:
        add("| n/a | | | | |")
    have = {r.get("stage") for r in stage_rows}
    missing = [x for x in ["synth", "floorplan", "place", "cts", "route", "gds", "drc"]
               if x not in have]
    if missing:
        add(f"\n_No CSV row for: {', '.join(missing)}_ - either the stage was not run for this "
            "tier (budget stop) or its wrapper was interrupted. The stage's own ORFS log is in "
            "the flow tree and any artifacts/metrics it produced are still used above.")
    add("\nPeak RSS is the summed resident set of the stage's own process tree "
        "(make -> openroad/yosys/klayout), sampled every second by `scripts/stage_run.sh`; "
        "wall time is the ORFS stage (including its own sub-makes). A non-zero rc is either a "
        "tool failure (e.g. the KLayout DRC deck, see caveats) or a wrapper-level "
        "interruption while the flows were being edited; the stage log says which.\n")

    add("## 6. RTL provenance (snapshot + patch layer)\n")
    add(f"- Snapshot: `RTL/fpga_snapshot_{patch['snapshot']}/` (verbatim copies + SHA256SUMS + MANIFEST_CHECK.tsv)")
    add(f"- Generated RTL: `RTL/asic/` ({metrics['rtl']['closure_files']} files in this tier's closure)")
    if patch["rules"]:
        add(f"- Patch rules applied: {json.dumps(patch['rules'])}")
        add(f"- Files changed vs FPGA source: **{patch['files_changed']}**, "
            f"lines +{patch['added']}/-{patch['removed']}")
    add("")
    if patch["files"]:
        add("| file | + | - | R1 prim | R2 attr | R2 comment | R3 initial |")
        add("| :--- | ---: | ---: | ---: | ---: | ---: | ---: |")
        for row in patch["files"]:
            rr = row["rules"]
            add(f"| {row['file']} | {row['added']} | {row['removed']} | {rr['r1_prim']} | "
                f"{rr['r2_attr']} | {rr['r2_comment']} | {rr['r3_initial']} |")
        add("")

    if mem:
        add(f"### Memory inventory (Yosys `memory_collect`, tier knobs applied)\n")
        add(f"- {mem['memories']} arrays, **{mem['total_bits']:,} bits** "
            f"({mem['total_kib']} KiB), defines: `{', '.join(mem.get('verilog_defines') or ['-'])}`")
        add("")
        add("| kind | arrays | bits |")
        add("| :--- | ---: | ---: |")
        for k, v in sorted(mem["by_kind"].items(), key=lambda kv: -kv[1]["bits"]):
            add(f"| {k} | {v['count']} | {v['bits']:,} |")
        add("")
    add("## 7. Memory strategy for this tier\n")
    add(f"- `SYNTH_MEMORY_MAX_BITS = {cfg.get('SYNTH_MEMORY_MAX_BITS','(ORFS default 4096)')}`")
    add(f"- `VERILOG_DEFINES = {cfg.get('VERILOG_DEFINES','(none)')}`")
    add(f"- `SYNTH_HIERARCHICAL = {cfg.get('SYNTH_HIERARCHICAL','0')}`, "
        f"`SYNTH_MINIMUM_KEEP_SIZE = {cfg.get('SYNTH_MINIMUM_KEEP_SIZE','(ORFS default)')}`")
    add("- All memories are mapped to flip-flops by Yosys (`memory_map`); no SRAM macro is "
        "instantiated in this run, so the area/power numbers contain an FF model of the "
        "memories instead of real bit-cells.\n")

    add("## 8. Artefacts\n")
    add("Large files stay in the ORFS tree (iCloud is not used as a GDS store):\n")
    add("| file | size (MB) | path | SHA-256 |")
    add("| :--- | ---: | :--- | :--- |")
    for art in artefacts:
        add(f"| {art['file']} | {art['bytes']/1e6:.2f} | `{art['path']}` | `{art['sha256'][:32]}...` |")
    if not artefacts:
        add("| n/a | | | |")
    add("")
    if copied:
        add(f"Copied into this directory: {', '.join(sorted(set(copied))[:12])}"
            + (" ..." if len(copied) > 12 else "") + " (raw reports in `raw_reports/`)")
    add("")

    add("## 9. Caveats (read before quoting a number)\n")
    add(f"1. **Corner**: ORFS asap7 defaults to `CORNER=BC` ({metrics['liberty_corner']}) — "
        "fast/fast liberty, 0.77 V, 25 C. These are best-case numbers, not sign-off.")
    add("2. **Unit fix**: the previous ALU SDC asked for `-period 1.0` believing 1 ns; with "
        "ASAP7 liberty (`1ps`) OpenSTA read it as 1 ps. That is why the old report showed "
        "WNS -193 ps against a \"1 GHz\" clock. This flow always writes the period in ps "
        "and the collector derives every frequency from ps.")
    add("3. **Memories**: FF-mapped (see section 7). The FPGA design uses ~220 BSRAM "
        "(3.4 Mbit in the engine); a real ASIC would need SRAM macros for that.")
    add("4. **I/O delay** is 20% of the period on every port, so I/O-bound paths see "
        f"{0.2*period:.0f} ps of external delay. The Fmax sweep in section 4 keeps that "
        "20% relationship, so it closes at a *smaller* period than `period - WNS` "
        "(which holds the I/O delay at the target value); both numbers are in the table.")
    add("5. **KLayout DRC** (`asap7.lydrc`, a KLayout macro XML) cannot be executed by the "
        "KLayout install here: the `klayout` in PATH is the Python-API wrapper (0.30.10) and "
        "the ORFS `drc` target feeds the XML to `-r`, which fails at line 1 "
        "(`Report-OpenROAD/<tier>/logs/drc.log`). The DRC number reported is OpenROAD's own "
        "detailed-route DRC count, not a foundry deck.")
    add("6. **Peak RSS** is the summed resident set of openroad/yosys/klayout processes "
        "sampled every second by `scripts/stage_run.sh`; when several tiers ran at the same "
        "time it is an upper bound for the stage.")
    add("7. **DRC** is the OpenROAD detailed-route DRC count "
        "(`detailedroute__route__drc_errors`) plus the KLayout report if it was produced; "
        "it is not a foundry sign-off deck.")
    add("")

    with open(report / "ASIC_SUMMARY_REPORT.md", "w") as f:
        f.write("\n".join(L))

    print(f"[OK] {report/'ASIC_SUMMARY_REPORT.md'}")
    print(f"[OK] {report/'metrics.json'}")
    print(f"[OK] deepest stage: {deepest}; "
          f"timing {'PASS' if timing_ok else ('FAIL' if wns is not None else 'n/a')}; "
          f"DRC {'CLEAN' if drc_ok else drc}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
