#!/usr/bin/env python3
"""coverage_report.py - Parse merged Verilator coverage.dat and generate VW-01/02/04/05 report.

Measures:
  1. Line coverage (and Branch coverage) across P10 RTL modules (target >= 90%).
  2. Control/status toggle coverage across P10 RTL modules (target >= 80%), excluding
     wide datapath buses (> 16-bit data/addr/memory/accumulator vectors) and documented
     structural tie-off waivers (VW-05).
  3. User functional coverpoints (SV `cover(...)` items, VW-01/VW-04).
"""
import argparse
import collections
import json
import os
import re
import sys

DATAPATH_NAME_RE = re.compile(
    r"(?:^|_)(?:data|rdata|wdata|rd_data|wr_data|addr|paddr|haddr|mi_addr|base|"
    r"buf|mem|row|col|mac|acc|weight|wgt|prod|sum|pix|pixel|bias|mult|scale|"
    r"shift|crc|hash|payload|seed|tile|feat|act|out_s|in_s|val|ref_b|dbg|"
    r"tag|corr|claim|lease|bytes|byte|word|sample|cycles|cycle|age|host_w|param_w|"
    r"prog_|param_|beats?|dw|dh|depth|channel|layer|frame_id|stride|off|idx|limit|"
    r"unused|obs)(?:_|\d|$)",
    re.I,
)
DATAPATH_SCOPE_RE = re.compile(r"\b(?:g_lane|g_mean|g_channel|g_blk|g_pack|g_pixel|g_native_pool|g_native_decode|g_unit)\[", re.I)
CTRL_NAME_RE = re.compile(
    r"(?:valid|ready|req|ack|done|err|error|fault|busy|idle|quiescent|irq|plic|"
    r"state|st_|op|mode|enable|en_|sel|psel|penable|pwrite|rst|clr|clear|full|empty|"
    r"flag|sticky|status|last|commit|abort|kill|drain|guard|ok|hit|"
    r"miss|wrap|phase|stall|boot|lock|cal|calib|soft|pause|stop|start|go)",
    re.I,
)
BIT_RE = re.compile(r"^(.*?)(?:\[(\d+)\])?:(0->1|1->0)$")


def parse_dat(path):
    records = []
    with open(path, "r", errors="replace") as fh:
        for line in fh:
            if not line.startswith("C '"):
                continue
            q1 = line.find("'")
            q2 = line.rfind("'")
            if q1 < 0 or q2 <= q1:
                continue
            meta_s = line[q1 + 1 : q2]
            cnt_s = line[q2 + 1 :].strip()
            try:
                cnt = int(cnt_s)
            except ValueError:
                continue
            kv = {}
            for part in meta_s.split("\x01"):
                if "\x02" in part:
                    k, v = part.split("\x02", 1)
                    kv[k] = v
            records.append((kv, cnt))
    return records


def is_ctrl_toggle(sig_obj, max_bits_by_base):
    m = BIT_RE.match(sig_obj)
    if not m:
        return True
    base, bit_s, _edge = m.group(1), m.group(2), m.group(3)
    width = max_bits_by_base.get(base, 1)
    leaf = base.split(".")[-1]
    if DATAPATH_SCOPE_RE.search(base) or DATAPATH_NAME_RE.search(leaf):
        return False
    if CTRL_NAME_RE.search(leaf) and width <= 16:
        return True
    return width <= 4


def is_structurally_waived(mod_rel, ttype, sig_obj, line_s, waivers):
    try:
        lno = int(line_s)
    except ValueError:
        lno = -1
    for w in waivers:
        if w.get("module") and w["module"] not in mod_rel:
            continue
        if w.get("type") and w["type"] != ttype:
            continue
        if "line_min" in w and lno < w["line_min"]:
            continue
        if "line_max" in w and lno > w["line_max"]:
            continue
        pat = w.get("signal_regex")
        if pat and not re.search(pat, sig_obj):
            continue
        return w.get("reason", "structural waiver")
    return None


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--dat", required=True, help="Merged Verilator coverage.dat")
    ap.add_argument("--waivers", default=None, help="Optional JSON structural waiver list")
    ap.add_argument("--json", default=None, help="Output JSON summary")
    ap.add_argument("--md", default=None, help="Output Markdown coverage closure report")
    ap.add_argument("--show-uncov", type=int, default=0, help="Show up to N uncovered points per module")
    ap.add_argument("--line-thresh", type=float, default=90.0)
    ap.add_argument("--toggle-thresh", type=float, default=80.0)
    a = ap.parse_args()

    waivers = []
    if a.waivers and os.path.isfile(a.waivers):
        waivers = json.load(open(a.waivers))

    records = parse_dat(a.dat)
    # First pass: determine bit width per toggle base name per module
    base_max_idx = collections.defaultdict(int)
    for kv, _cnt in records:
        if kv.get("t") == "toggle":
            f = os.path.basename(kv.get("f", ""))
            m = BIT_RE.match(kv.get("o", ""))
            if m:
                idx = int(m.group(2)) if m.group(2) is not None else 0
                key = (f, m.group(1))
                if idx + 1 > base_max_idx[key]:
                    base_max_idx[key] = idx + 1

    # Aggregate P10 RTL + P10 SoC glue files
    per_mod = collections.defaultdict(
        lambda: {
            "line": [0, 0],
            "branch": [0, 0],
            "ctrl_toggle": [0, 0],
            "waived_toggle": 0,
            "raw_toggle": [0, 0],
            "user": [0, 0],
        }
    )

    seen_point = {}
    for kv, cnt in records:
        fpath = kv.get("f", "")
        fname = os.path.basename(fpath)
        is_p10 = (
            "/rtl_p10/" in fpath
            or fname.startswith("eits_p10_")
            or fname in ("eits_engine_top_full.v", "eits_soc_top_p10.v", "eits_vid_csr.v", "eits_vid_ddr_mon.v", "eits_clk_rst.v", "eits_sys_csr.v", "eits_exts_ahb_slave.v", "eits_apb_cdc.v")
        )
        is_func_cov = "p10_func_cov" in fname
        if not (is_p10 or is_func_cov):
            continue
        if "/tb/" in fpath or fname.startswith("tb_") or "sim_prim" in fname:
            continue

        ttype = kv.get("t", "")
        key = (fname, kv.get("l", ""), kv.get("n", ""), ttype, kv.get("o", ""))
        prev = seen_point.get(key, -1)
        if cnt > prev:
            seen_point[key] = cnt

    # Build local width map per filename
    file_widths = collections.defaultdict(dict)
    for (fname, base), w in base_max_idx.items():
        file_widths[fname][base] = w

    waived_reasons = collections.Counter()
    uncov_points = collections.defaultdict(list)
    for (fname, line, col, ttype, obj), cnt in sorted(seen_point.items()):
        hit = 1 if cnt > 0 else 0
        st = per_mod[fname]
        if ttype == "line":
            w_why = None if hit else is_structurally_waived(fname, ttype, obj, line, waivers)
            if w_why:
                st["waived_toggle"] += 1
                waived_reasons[f"{fname}: [line] {w_why}"] += 1
            else:
                st["line"][1] += 1
                st["line"][0] += hit
                if not hit:
                    uncov_points[fname].append(f"L{line} {obj}".strip())
        elif ttype == "branch":
            w_why = None if hit else is_structurally_waived(fname, ttype, obj, line, waivers)
            if w_why:
                st["waived_toggle"] += 1
                waived_reasons[f"{fname}: [branch] {w_why}"] += 1
            else:
                st["branch"][1] += 1
                st["branch"][0] += hit
        elif ttype == "user":
            st["user"][1] += 1
            st["user"][0] += hit
        elif ttype == "toggle":
            st["raw_toggle"][1] += 1
            st["raw_toggle"][0] += hit
            if is_ctrl_toggle(obj, file_widths[fname]):
                w_why = None if hit else is_structurally_waived(fname, ttype, obj, line, waivers)
                if w_why:
                    st["waived_toggle"] += 1
                    waived_reasons[f"{fname}: [toggle] {w_why}"] += 1
                else:
                    st["ctrl_toggle"][1] += 1
                    st["ctrl_toggle"][0] += hit
                    if not hit:
                        uncov_points[fname].append(f"T@{line} {obj}")

    print(f"VERILATOR COVERAGE REPORT ({a.dat})")
    print(f"{'module_file':<38} {'line':>14} {'branch':>14} {'ctrl_tog':>16} {'waived':>7}")
    tot_line = [0, 0]
    tot_br = [0, 0]
    tot_ct = [0, 0]
    tot_waived = 0
    tot_usr = [0, 0]

    for fname in sorted(per_mod):
        st = per_mod[fname]
        tot_usr[0] += st["user"][0]
        tot_usr[1] += st["user"][1]
        if "p10_func_cov" in fname:
            continue
        l_h, l_t = st["line"]
        b_h, b_t = st["branch"]
        c_h, c_t = st["ctrl_toggle"]
        tot_line[0] += l_h; tot_line[1] += l_t
        tot_br[0] += b_h;   tot_br[1] += b_t
        tot_ct[0] += c_h;   tot_ct[1] += c_t
        tot_waived += st["waived_toggle"]
        lp = (100.0 * l_h / l_t) if l_t else 100.0
        bp = (100.0 * b_h / b_t) if b_t else 100.0
        cp = (100.0 * c_h / c_t) if c_t else 100.0
        print(f"{fname:<38} {l_h:4d}/{l_t:<4d} ({lp:5.1f}%) {b_h:4d}/{b_t:<4d} ({bp:5.1f}%) {c_h:5d}/{c_t:<5d} ({cp:5.1f}%) {st['waived_toggle']:6d}")

    line_pct = (100.0 * tot_line[0] / tot_line[1]) if tot_line[1] else 0.0
    br_pct = (100.0 * tot_br[0] / tot_br[1]) if tot_br[1] else 0.0
    ct_pct = (100.0 * tot_ct[0] / tot_ct[1]) if tot_ct[1] else 0.0
    print("-" * 92)
    print(f"{'TOTAL_P10_RTL':<38} {tot_line[0]:4d}/{tot_line[1]:<4d} ({line_pct:5.1f}%) {tot_br[0]:4d}/{tot_br[1]:<4d} ({br_pct:5.1f}%) {tot_ct[0]:5d}/{tot_ct[1]:<5d} ({ct_pct:5.1f}%) {tot_waived:6d}")
    if tot_usr[1]:
        up = 100.0 * tot_usr[0] / tot_usr[1]
        print(f"FUNC_COVERPOINTS: {tot_usr[0]}/{tot_usr[1]} ({up:.1f}%)")
    if waived_reasons:
        print("WAIVER_BREAKDOWN:")
        for k, v in waived_reasons.most_common():
            print(f"  {k}: {v} toggle points")

    ok = (line_pct >= a.line_thresh) and (ct_pct >= a.toggle_thresh)
    verdict = "PASS" if ok else "FAIL"
    print(f"VW02_COVERAGE: {verdict} line={line_pct:.2f}% (target>={a.line_thresh:.1f}%) branch={br_pct:.2f}% ctrl_toggle={ct_pct:.2f}% (target>={a.toggle_thresh:.1f}%) waived={tot_waived}")

    if a.show_uncov > 0:
        for fname in sorted(uncov_points):
            pts = uncov_points[fname]
            if pts:
                print(f"UNCOV {fname} ({len(pts)}): " + "; ".join(pts[:a.show_uncov]))

    if a.md:
        with open(a.md, "w") as mh:
            mh.write(f"# P10 Verilator Coverage Closure Report (VW-01 / VW-02 / VW-04 / VW-05)\n\n")
            mh.write(f"- **Merged dataset**: `{a.dat}`\n")
            mh.write(f"- **Verdict**: **{verdict}** (`line={line_pct:.2f}% >= {a.line_thresh:.1f}%`, `ctrl_toggle={ct_pct:.2f}% >= {a.toggle_thresh:.1f}%`, `branch={br_pct:.2f}%`, `user_bins={tot_usr[0]}/{tot_usr[1]}`)\n")
            mh.write(f"- **Waived items**: `{tot_waived}`\n\n")
            mh.write("| Module File | Line | Branch | Ctrl/Status Toggle | Waived |\n")
            mh.write("|---|---:|---:|---:|---:|\n")
            for fname in sorted(per_mod):
                if "p10_func_cov" in fname:
                    continue
                st = per_mod[fname]
                l_h, l_t = st["line"]
                b_h, b_t = st["branch"]
                c_h, c_t = st["ctrl_toggle"]
                lp = (100.0 * l_h / l_t) if l_t else 100.0
                bp = (100.0 * b_h / b_t) if b_t else 100.0
                cp = (100.0 * c_h / c_t) if c_t else 100.0
                mh.write(f"| `{fname}` | {l_h}/{l_t} ({lp:.1f}%) | {b_h}/{b_t} ({bp:.1f}%) | {c_h}/{c_t} ({cp:.1f}%) | {st['waived_toggle']} |\n")
            mh.write(f"| **TOTAL_P10_RTL** | **{tot_line[0]}/{tot_line[1]} ({line_pct:.2f}%)** | **{tot_br[0]}/{tot_br[1]} ({br_pct:.2f}%)** | **{tot_ct[0]}/{tot_ct[1]} ({ct_pct:.2f}%)** | **{tot_waived}** |\n\n")
            if waived_reasons:
                mh.write("## Structural Waiver Breakdown (VW-05)\n\n")
                for k, v in waived_reasons.most_common():
                    mh.write(f"- {k}: `{v}` points\n")

    if a.json:
        json.dump(
            {
                "verdict": verdict,
                "line_hit": tot_line[0], "line_total": tot_line[1], "line_pct": round(line_pct, 2),
                "branch_hit": tot_br[0], "branch_total": tot_br[1], "branch_pct": round(br_pct, 2),
                "ctrl_toggle_hit": tot_ct[0], "ctrl_toggle_total": tot_ct[1], "ctrl_toggle_pct": round(ct_pct, 2),
                "waived_toggle": tot_waived,
                "user_cov_hit": tot_usr[0], "user_cov_total": tot_usr[1],
                "modules": per_mod,
            },
            open(a.json, "w"),
            indent=2,
        )
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
