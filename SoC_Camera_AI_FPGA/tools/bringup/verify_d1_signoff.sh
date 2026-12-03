#!/usr/bin/env bash
# verify_d1_signoff.sh — One-command post-PnR Gate D1 closure verifier for EyeInTheSky P10 (d1_21e).
#
# Runs all four Gate D1 post-PnR signoff checks WITHOUT invoking any Gowin EDA tool:
#   (a) Synthesis resource & d1_21e provenance check (eits_soc_top_p10_syn_rsc.xml T_Bsram=212,
#       u_dq BSRAM=0 [BRAM_DATA=0], u_dwr BSRAM=2 [DWR_STYLE=3], live RTL timestamps/SHAs,
#       and stale d1_19 BSRAM=226 rejection).
#   (b) PnR report check (impl/pnr/eits_soc_top_p10.rpt.txt + PnR log): 0 unrouted nets,
#       PRIMARY 8/8 with BOTH cmos_pclk_d AND u_ae350/n250_3, BSRAM=264/340, bitstream <= 6 MiB.
#   (c) Route & STA check via Verification/analysis/check_p10_route.py (ROUTE_STA_D1: PASS).
#   (d) Post-route AHB64 request-bundle timing check across all 360 ddr_hclk -> clk_x1 pairs via
#       Documents/Report/Progress/evidence_20261128_p10c_arch/audit/bundle_timing/measure_bundle.py.
#
# Exit codes:
#   0 = All 4 checks PASS (Gate D1 signoff ready; note physical silicon caveats in bundle_summary.json)
#   1 = One or more checks FAIL (or BLOCKED in live mode)
#   2 = CLI usage error

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
FPGA_DIR="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
REPO_ROOT="$(cd "$FPGA_DIR/.." && pwd -P)"

MODE="live"
SYN_DIR=""
PNR_DIR=""
VG_PATH=""
OUT_DIR=""
EXPECTED_SYN_BSRAM=212
EXPECTED_PNR_BSRAM=264

usage() {
    cat <<'EOF'
Usage: verify_d1_signoff.sh [OPTIONS]

Options:
  --mode live|archive          Verification mode (default: live).
                               live: checks SoC_Camera_AI_FPGA/impl/ against live d1_21e RTL.
                               archive: checks an archived PnR directory (e.g., d1_13_pnr).
  --archive-dir <dir>          Shorthand for --mode archive --syn-dir <dir> --pnr-dir <dir>.
  --syn-dir <dir>              Synthesis output directory (default: <fpga>/impl/gwsynthesis).
  --pnr-dir <dir>              PnR output directory (default: <fpga>/impl/pnr).
  --vg <path>                  Explicit path to eits_soc_top_p10.vg (overrides <syn-dir>/eits_soc_top_p10.vg).
  --out-dir <dir>              Output directory for logs, bundle_timing/, and d1_signoff_summary.json.
  --expected-syn-bsram <N>     Expected synthesis top T_Bsram (default: 212; rejects stale d1_19 226).
  --expected-pnr-bsram <N>     Expected PnR physical BSRAM usage (default: 264; rejects stale d1_19 292).
  -h, --help                   Show this help message.

Examples:
  # Immediately after Gowin IDE finishes live d1_21e Synthesize + Place & Route:
  ./SoC_Camera_AI_FPGA/tools/bringup/verify_d1_signoff.sh

  # Self-test against archived d1_13_pnr:
  ./SoC_Camera_AI_FPGA/tools/bringup/verify_d1_signoff.sh \
    --archive-dir Documents/Report/Progress/evidence_20261128_185313_gemini_p10c.bFyHrg/pnr/d1_13_pnr
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --mode)
            [[ $# -ge 2 ]] || { echo "ERROR: --mode requires an argument" >&2; exit 2; }
            MODE="$2"; shift 2 ;;
        --archive-dir)
            [[ $# -ge 2 ]] || { echo "ERROR: --archive-dir requires an argument" >&2; exit 2; }
            MODE="archive"; SYN_DIR="$2"; PNR_DIR="$2"; shift 2 ;;
        --syn-dir)
            [[ $# -ge 2 ]] || { echo "ERROR: --syn-dir requires an argument" >&2; exit 2; }
            SYN_DIR="$2"; shift 2 ;;
        --pnr-dir)
            [[ $# -ge 2 ]] || { echo "ERROR: --pnr-dir requires an argument" >&2; exit 2; }
            PNR_DIR="$2"; shift 2 ;;
        --vg)
            [[ $# -ge 2 ]] || { echo "ERROR: --vg requires an argument" >&2; exit 2; }
            VG_PATH="$2"; shift 2 ;;
        --out-dir)
            [[ $# -ge 2 ]] || { echo "ERROR: --out-dir requires an argument" >&2; exit 2; }
            OUT_DIR="$2"; shift 2 ;;
        --expected-syn-bsram)
            [[ $# -ge 2 ]] || { echo "ERROR: --expected-syn-bsram requires an argument" >&2; exit 2; }
            EXPECTED_SYN_BSRAM="$2"; shift 2 ;;
        --expected-pnr-bsram)
            [[ $# -ge 2 ]] || { echo "ERROR: --expected-pnr-bsram requires an argument" >&2; exit 2; }
            EXPECTED_PNR_BSRAM="$2"; shift 2 ;;
        -h|--help)
            usage; exit 0 ;;
        *)
            echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

if [[ "$MODE" != "live" && "$MODE" != "archive" ]]; then
    echo "ERROR: --mode must be 'live' or 'archive' (got '$MODE')" >&2
    exit 2
fi

if [[ -z "$SYN_DIR" ]]; then
    SYN_DIR="$FPGA_DIR/impl/gwsynthesis"
fi
if [[ -z "$PNR_DIR" ]]; then
    PNR_DIR="$FPGA_DIR/impl/pnr"
fi

# Resolve paths if they exist
[[ -d "$SYN_DIR" ]] && SYN_DIR="$(cd "$SYN_DIR" && pwd -P)"
[[ -d "$PNR_DIR" ]] && PNR_DIR="$(cd "$PNR_DIR" && pwd -P)"
if [[ -n "$VG_PATH" && -f "$VG_PATH" ]]; then
    VG_PATH="$(cd "$(dirname "$VG_PATH")" && pwd -P)/$(basename "$VG_PATH")"
fi

TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/eits_d1_signoff.XXXXXX")"
trap 'rm -rf "$TMP_ROOT"' EXIT

if [[ -z "$OUT_DIR" ]]; then
    OUT_DIR="$TMP_ROOT/out"
fi
mkdir -p "$OUT_DIR"
OUT_DIR="$(cd "$OUT_DIR" && pwd -P)"

CHECK_ROUTE_PY="$FPGA_DIR/Verification/analysis/check_p10_route.py"
MEASURE_BUNDLE_PY="$REPO_ROOT/Documents/Report/Progress/evidence_20261128_p10c_arch/audit/bundle_timing/measure_bundle.py"

if [[ ! -f "$CHECK_ROUTE_PY" ]]; then
    echo "ERROR: missing required script: $CHECK_ROUTE_PY" >&2
    exit 2
fi
if [[ ! -f "$MEASURE_BUNDLE_PY" ]]; then
    echo "ERROR: missing required script: $MEASURE_BUNDLE_PY" >&2
    exit 2
fi

PYTHON_BIN="${PYTHON:-python3}"

echo "================================================================================"
echo "EyeInTheSky P10 Post-PnR Gate D1 Signoff Verifier"
echo "================================================================================"
echo "Mode               : $MODE"
echo "Repo root          : $REPO_ROOT"
echo "Synthesis dir      : $SYN_DIR"
echo "PnR dir            : $PNR_DIR"
echo "Explicit .vg       : ${VG_PATH:-<auto>}"
echo "Output dir         : $OUT_DIR"
echo "Expected BSRAM     : syn=${EXPECTED_SYN_BSRAM}, pnr=${EXPECTED_PNR_BSRAM}/340"
echo "Timestamp          : $(date -u '+%Y-%m-%dT%H:%M:%SZ')"
echo "================================================================================"

"$PYTHON_BIN" -B - "$REPO_ROOT" "$FPGA_DIR" "$MODE" "$SYN_DIR" "$PNR_DIR" "${VG_PATH:-}" "$OUT_DIR" "$TMP_ROOT" "$EXPECTED_SYN_BSRAM" "$EXPECTED_PNR_BSRAM" "$CHECK_ROUTE_PY" "$MEASURE_BUNDLE_PY" <<'PYEOF'
import datetime
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

(
    repo_root_s,
    fpga_dir_s,
    mode,
    syn_dir_s,
    pnr_dir_s,
    vg_override_s,
    out_dir_s,
    tmp_root_s,
    exp_syn_bsram_s,
    exp_pnr_bsram_s,
    check_route_py_s,
    measure_bundle_py_s,
) = sys.argv[1:]

repo_root = Path(repo_root_s)
fpga_dir = Path(fpga_dir_s)
syn_dir = Path(syn_dir_s)
pnr_dir = Path(pnr_dir_s)
out_dir = Path(out_dir_s)
tmp_root = Path(tmp_root_s)
exp_syn_bsram = int(exp_syn_bsram_s)
exp_pnr_bsram = int(exp_pnr_bsram_s)
check_route_py = Path(check_route_py_s)
measure_bundle_py = Path(measure_bundle_py_s)

# Canonical promoted live d1_21e SHAs (shared clock contract + promoted West Hybrid-49 CST + d1_21e RTL + pins)
D1_21E_EXPECTED_SHAS = {
    "src/rtl_soc/eits_soc_top_p10.v": "6c91811a62631d2369f3bc1007ef878434725bf0c6c822979bf2db338445c203",
    "src/rtl_p10/eits_p10_clk_rst.v": "341c8f3628fa1ae7bcb5e5a1d49dbf07b0ab84bdc44f7b7f9f79fb7cd7142652",
    "src/constraints/eits_soc_p10.sdc": "ae67eef2fef6fe9dcb4f9beec9ff46348249efd3ea4922cdf654ad17c9202b79",
    "src/constraints/eits_soc_p10.cst": "d19565b5358fc0349ba835d759e87bf842d5c5bba98beb4c331b4733a634a194",
    "src/rtl_p10/eits_p10_ddr_arb.v": "4f6a506a2f4909dc3506efd22e13bb56393f3680fc87ab6442ad28d9c5585707",
    "src/rtl_p10/eits_p10_eng_xing.v": "c380b479d5344cb969520149d03b3b83aae92eb9a937bac977ae7592f1416b97",
    "src/rtl_p10/eits_p10_ahb64_bridge_rc.v": "29bab5a4a1f5e2801bd52dcb252a673523b49f10b5fd859ad0d4429bd4f0a94b",
    "Verification/pins/p10_variants.sha256": "16f162a3ef411fdd91a00cb4e97f86e8608a108ac47e17e48226d3ed33cd4145",
}

def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def fmt_mtime(path: Path) -> str:
    ts = path.stat().st_mtime
    return datetime.datetime.fromtimestamp(ts).strftime("%Y-%m-%d %H:%M:%S")

def parse_leading_int(val):
    if not val:
        return 0
    m = re.match(r"\s*(\d+)", val)
    return int(m.group(1)) if m else 0

def find_submodule(root, path_parts):
    cur = root
    for part in path_parts:
        nxt = None
        for child in cur.findall("SubModule"):
            if child.attrib.get("name") == part:
                nxt = child
                break
        if nxt is None:
            return None
        cur = nxt
    return cur

results = {
    "mode": mode,
    "syn_dir": str(syn_dir),
    "pnr_dir": str(pnr_dir),
    "checks": {},
}

# Locate files
syn_rsc_xml = syn_dir / "eits_soc_top_p10_syn_rsc.xml"
vg_file = Path(vg_override_s) if vg_override_s else (syn_dir / "eits_soc_top_p10.vg")
rpt_txt = pnr_dir / "eits_soc_top_p10.rpt.txt"
tr_file = pnr_dir / "eits_soc_top_p10.tr"
vo_file = pnr_dir / "eits_soc_top_p10.vo"
sdf_file = pnr_dir / "eits_soc_top_p10.sdf"
fs_file = pnr_dir / "eits_soc_top_p10.fs"
bin_file = pnr_dir / "eits_soc_top_p10.bin"

# PnR log: prefer eits_soc_top_p10.log (Gowin IDE / exp3), fallback to gw_sh.log (batch archive)
if (pnr_dir / "eits_soc_top_p10.log").is_file():
    pnr_log = pnr_dir / "eits_soc_top_p10.log"
elif (pnr_dir / "gw_sh.log").is_file():
    pnr_log = pnr_dir / "gw_sh.log"
else:
    pnr_log = pnr_dir / "eits_soc_top_p10.log"

# ==============================================================================
# CHECK (a): Synthesis BSRAM=212 & d1_21e RTL Provenance
# ==============================================================================
print("\n[CHECK (a)] Synthesis Resource (BSRAM=212) & d1_21e RTL Provenance")
a_errors = []
a_info = {}

if not syn_rsc_xml.is_file():
    a_errors.append(f"Missing synthesis resource XML: {syn_rsc_xml}")
else:
    a_info["syn_rsc_xml"] = str(syn_rsc_xml)
    a_info["syn_rsc_mtime"] = fmt_mtime(syn_rsc_xml)
    try:
        tree = ET.parse(syn_rsc_xml)
        root = tree.getroot()
        top_name = root.attrib.get("name", "")
        t_bsram_raw = root.attrib.get("T_Bsram", "")
        t_bsram = parse_leading_int(t_bsram_raw)
        a_info["top_module"] = top_name
        a_info["T_Bsram"] = t_bsram
        a_info["T_Register"] = parse_leading_int(root.attrib.get("T_Register"))
        a_info["T_Lut"] = parse_leading_int(root.attrib.get("T_Lut"))
        a_info["T_Alu"] = parse_leading_int(root.attrib.get("T_Alu"))

        print(f"  syn_rsc.xml : {syn_rsc_xml} (mtime {a_info['syn_rsc_mtime']})")
        print(f"  Top Module  : {top_name}  T_Bsram={t_bsram_raw}  T_Reg={a_info['T_Register']}  T_Lut={a_info['T_Lut']}  T_Alu={a_info['T_Alu']}")

        if top_name != "eits_soc_top_p10":
            a_errors.append(f"Unexpected top module '{top_name}' (expected 'eits_soc_top_p10')")
        if t_bsram != exp_syn_bsram:
            stale_hint = " (STALE d1_19 netlist detected! Re-run Synthesize on live d1_21e!)" if t_bsram == 226 else ""
            a_errors.append(f"Synthesis T_Bsram={t_bsram}, expected {exp_syn_bsram}{stale_hint}")

        # Verify d1_21e specific submodule BSRAM folding
        u_dq = find_submodule(root, ["g_hub.u_ddr_hub", "u_arb", "u_dq"])
        u_dwr = find_submodule(root, ["g_hub.u_xing", "u_dwr"])
        if u_dq is None:
            a_errors.append("Missing submodule g_hub.u_ddr_hub/u_arb/u_dq in syn_rsc.xml")
        else:
            dq_bsram = parse_leading_int(u_dq.attrib.get("T_Bsram") or u_dq.attrib.get("Bsram"))
            a_info["u_dq_bsram"] = dq_bsram
            print(f"  u_dq BSRAM  : {dq_bsram} (expected 0 for d1_21e .BRAM_DATA(0))")
            if dq_bsram != 0:
                a_errors.append(f"u_dq uses {dq_bsram} BSRAM (expected 0 for d1_21e .BRAM_DATA(0); stale d1_19 uses 8!)")

        if u_dwr is None:
            a_errors.append("Missing submodule g_hub.u_xing/u_dwr in syn_rsc.xml")
        else:
            dwr_bsram = parse_leading_int(u_dwr.attrib.get("T_Bsram") or u_dwr.attrib.get("Bsram"))
            dwr_children = [c.attrib.get("name", "") for c in u_dwr.findall("SubModule")]
            a_info["u_dwr_bsram"] = dwr_bsram
            a_info["u_dwr_children"] = dwr_children
            print(f"  u_dwr BSRAM : {dwr_bsram} children={dwr_children} (expected 2 + g_folded.u_ram for d1_21e DWR_STYLE=3)")
            if dwr_bsram != 2 or "g_folded.u_ram" not in dwr_children:
                a_errors.append(
                    f"u_dwr has BSRAM={dwr_bsram}, children={dwr_children} "
                    "(expected BSRAM=2 with g_folded.u_ram for d1_21e DWR_STYLE=3; stale d1_19 uses 8 + g_bram.g_ram4g.u_ram!)"
                )
    except ET.ParseError as exc:
        a_errors.append(f"XML parse error in {syn_rsc_xml}: {exc}")

# Live RTL SHA & timestamp verification (live mode)
if mode == "live":
    a_info["live_rtl_shas"] = {}
    for rel, exp_sha in D1_21E_EXPECTED_SHAS.items():
        p = fpga_dir / rel
        if not p.is_file():
            a_errors.append(f"Missing live RTL/constraint file: {p}")
            continue
        got_sha = sha256_file(p)
        a_info["live_rtl_shas"][rel] = got_sha
        if got_sha != exp_sha:
            a_errors.append(f"Live file SHA mismatch for {rel}: got {got_sha[:12]}..., expected d1_21e {exp_sha[:12]}...")
    print(f"  Live d1_21e SHAs checked: {len(a_info['live_rtl_shas'])}/{len(D1_21E_EXPECTED_SHAS)}")

    if not vg_file.is_file():
        a_errors.append(f"Missing synthesized netlist: {vg_file}")
    else:
        vg_mtime = vg_file.stat().st_mtime
        a_info["vg_path"] = str(vg_file)
        a_info["vg_mtime"] = fmt_mtime(vg_file)
        a_info["vg_sha256"] = sha256_file(vg_file)
        print(f"  Netlist .vg : {vg_file} (mtime {a_info['vg_mtime']})")

        # Check all live RTL & constraints against .vg and _syn_rsc.xml mtimes
        src_files = []
        for pattern in ("src/rtl_p10/*.v", "src/rtl_soc/**/*.v", "src/constraints/eits_soc_p10.cst", "src/constraints/eits_soc_p10.sdc"):
            src_files.extend(sorted(fpga_dir.glob(pattern)))
        newer_than_vg = []
        for sf in src_files:
            if sf.is_file() and sf.stat().st_mtime > vg_mtime:
                newer_than_vg.append((str(sf.relative_to(fpga_dir)), fmt_mtime(sf)))
        if newer_than_vg:
            a_info["rtl_newer_than_vg"] = newer_than_vg
            sample = ", ".join(f"{name} ({ts})" for name, ts in newer_than_vg[:5])
            extra = f" (+{len(newer_than_vg)-5} more)" if len(newer_than_vg) > 5 else ""
            a_errors.append(f"Synthesized .vg ({a_info['vg_mtime']}) is OLDER than {len(newer_than_vg)} live RTL/constraint files: {sample}{extra}")

        # Verify .vg does not contain stale d1_19 g_bram_dm marker
        vg_text_sample = vg_file.read_text(errors="replace")
        if "g_bram_dm" in vg_text_sample:
            a_errors.append("Synthesized .vg contains 'g_bram_dm' (stale d1_19 BRAM_DATA=1 in eits_p10_ddr_dataq!)")

        # Verify PnR outputs are newer than .vg
        for label, pf in (("rpt.txt", rpt_txt), ("tr", tr_file), ("vo", vo_file), ("sdf", sdf_file)):
            if not pf.is_file():
                a_errors.append(f"Missing PnR output {label}: {pf}")
            elif pf.stat().st_mtime < vg_mtime:
                a_errors.append(f"PnR output {label} ({fmt_mtime(pf)}) is OLDER than synthesized .vg ({a_info['vg_mtime']})")
else:
    inputs_sha = pnr_dir / "inputs.sha256"
    if inputs_sha.is_file():
        lines = [ln for ln in inputs_sha.read_text().splitlines() if ln.strip()]
        a_info["archive_inputs_sha256_count"] = len(lines)
        print(f"  Archive manifest: {inputs_sha} ({len(lines)} pinned inputs)")

a_status = "PASS" if not a_errors else "FAIL"
results["checks"]["a_syn_provenance"] = {"status": a_status, "info": a_info, "errors": a_errors}
for err in a_errors:
    print(f"  FAIL: {err}")
print(f"  => CHECK (a): {a_status}")

# ==============================================================================
# CHECK (b): PnR Report (0 unrouted, PRIMARY 8/8 with cmos_pclk_d + n250_3, BSRAM 264/340)
# ==============================================================================
print("\n[CHECK (b)] PnR Report (Unrouted Nets, PRIMARY 8/8 Clocks, Physical BSRAM=264/340)")
b_errors = []
b_info = {}

if not rpt_txt.is_file():
    b_errors.append(f"Missing PnR report: {rpt_txt}")
else:
    rpt = rpt_txt.read_text(errors="replace")
    b_info["rpt_txt"] = str(rpt_txt)
    b_info["rpt_mtime"] = fmt_mtime(rpt_txt)

    if "Router Process stopped by user" in rpt:
        b_errors.append("PnR report shows 'Router Process stopped by user' (incomplete route)")

    m_part = re.search(r"<Part Number>:\s*(\S+)", rpt)
    m_ver = re.search(r"<Device Version>:\s*(\S+)", rpt)
    part = m_part.group(1) if m_part else "unknown"
    ver = m_ver.group(1) if m_ver else "unknown"
    b_info["part"] = part
    b_info["device_version"] = ver
    if part != "GW5AST-LV138FPG676AC1/I0":
        b_errors.append(f"Unexpected Part Number '{part}' (expected GW5AST-LV138FPG676AC1/I0)")
    if ver != "B":
        b_errors.append(f"Unexpected Device Version '{ver}' (expected B)")

    # Physical BSRAM
    m_bsram = re.search(r"^\s*BSRAM\s*\|\s*(\d+)\s*/\s*(\d+)\s*\|\s*(\d+%)", rpt, re.M)
    if not m_bsram:
        b_errors.append("Could not parse physical BSRAM usage from rpt.txt")
    else:
        pnr_bsram = int(m_bsram.group(1))
        pnr_bsram_tot = int(m_bsram.group(2))
        b_info["pnr_bsram"] = f"{pnr_bsram}/{pnr_bsram_tot}"
        print(f"  Physical BSRAM : {pnr_bsram}/{pnr_bsram_tot} ({m_bsram.group(3)}) (expected {exp_pnr_bsram}/340)")
        if pnr_bsram != exp_pnr_bsram or pnr_bsram_tot != 340:
            stale_hint = " (STALE d1_19!)" if pnr_bsram == 292 else ""
            b_errors.append(f"Physical BSRAM={pnr_bsram}/{pnr_bsram_tot}, expected {exp_pnr_bsram}/340{stale_hint}")

    # PRIMARY clock summary
    m_prim = re.search(r"^\s*PRIMARY\s*\|\s*(\d+)\s*/\s*(\d+)", rpt, re.M)
    if not m_prim:
        b_errors.append("Could not parse PRIMARY clock usage from rpt.txt")
    else:
        prim_used = int(m_prim.group(1))
        prim_tot = int(m_prim.group(2))
        b_info["primary_usage"] = f"{prim_used}/{prim_tot}"
        print(f"  PRIMARY Clocks : {prim_used}/{prim_tot} (expected 8/8)")
        if prim_used != 8 or prim_tot != 8:
            b_errors.append(f"PRIMARY clock usage is {prim_used}/{prim_tot} (expected 8/8)")

    # Parse Section 6. Global Clock Signals
    sec6_m = re.search(r"6\.\s+Global Clock Signals(.*?)(?:\n\s*\n\s*7\.|\Z)", rpt, re.S)
    primary_nets = []
    if sec6_m:
        for line in sec6_m.group(1).splitlines():
            m_row = re.match(r"^\s*([^\s|]+)\s*\|\s*PRIMARY\s*\|", line)
            if m_row:
                primary_nets.append(m_row.group(1).strip())
    b_info["primary_nets"] = primary_nets
    print(f"  PRIMARY Nets   : {', '.join(primary_nets) if primary_nets else '<none>'}")
    for req_net in ("cmos_pclk_d", "u_ae350/n250_3"):
        if req_net not in primary_nets:
            b_errors.append(f"Required clock net '{req_net}' is MISSING from PRIMARY global clocks!")
    if len(primary_nets) != 8:
        b_errors.append(f"Expected 8 PRIMARY nets in Global Clock Signals table, found {len(primary_nets)}")

# PnR log check (unrouted nets)
if not pnr_log.is_file():
    b_errors.append(f"Missing PnR log: {pnr_log}")
else:
    log_txt = pnr_log.read_text(errors="replace")
    b_info["pnr_log"] = str(pnr_log)
    unrouted_hits = [int(x) for x in re.findall(r"(\d+)\s+unrouted nets", log_txt, re.I)]
    routed_ok = "Placement and routing completed" in log_txt
    unrouted = max(unrouted_hits) if unrouted_hits else (0 if routed_ok else None)
    b_info["unrouted_nets"] = unrouted
    b_info["placement_and_routing_completed"] = routed_ok
    print(f"  PnR Log        : {pnr_log.name}  routed_completed={routed_ok}  unrouted_nets={unrouted}")
    if not routed_ok:
        b_errors.append(f"PnR log ({pnr_log.name}) does not contain 'Placement and routing completed'")
    if unrouted != 0:
        b_errors.append(f"Unrouted nets = {unrouted} (expected 0)")
    if re.search(r"^ERROR\b", log_txt, re.M):
        b_errors.append(f"PnR log ({pnr_log.name}) contains ERROR lines")

# Check compressed .bin bitstream size if present
if bin_file.is_file():
    bin_sz = bin_file.stat().st_size
    b_info["bitstream_bin_bytes"] = bin_sz
    print(f"  Bitstream .bin : {bin_file.name} ({bin_sz:,} B / 6,291,456 B limit)")
    if bin_sz == 0 or bin_sz > 0x600000:
        b_errors.append(f"Compressed bitstream .bin size {bin_sz} B exceeds 6 MiB (0x600000) partition limit!")
elif fs_file.is_file():
    b_info["bitstream_fs_bytes"] = fs_file.stat().st_size
    print(f"  Bitstream .fs  : {fs_file.name} ({fs_file.stat().st_size:,} B; note .bin not present in dir)")
else:
    b_errors.append(f"Neither {fs_file.name} nor {bin_file.name} found in {pnr_dir}")

b_status = "PASS" if not b_errors else "FAIL"
results["checks"]["b_pnr_report"] = {"status": b_status, "info": b_info, "errors": b_errors}
for err in b_errors:
    print(f"  FAIL: {err}")
print(f"  => CHECK (b): {b_status}")

# ==============================================================================
# CHECK (c): Route & STA Gate D1 via Verification/analysis/check_p10_route.py
# ==============================================================================
print("\n[CHECK (c)] Route & STA Verification (check_p10_route.py)")
c_errors = []
c_info = {}

bitstream_for_check = fs_file if fs_file.is_file() else bin_file
if not pnr_log.is_file() or not tr_file.is_file():
    c_errors.append(f"Missing inputs for check_p10_route.py (log={pnr_log.is_file()}, tr={tr_file.is_file()})")
else:
    cmd = [sys.executable, "-B", str(check_route_py)]
    # Build a synthetic stage dir when .vg is available so shared D1 clock topology (neural_clk = ae350 CLKOUT2) is verified
    use_stage = False
    if vg_file.is_file():
        stage_dir = tmp_root / "stage"
        stage_src = stage_dir / "src"
        stage_src.mkdir(parents=True, exist_ok=True)
        stage_files = {
            "eits_soc_top_p10.v": fpga_dir / "src/rtl_soc/eits_soc_top_p10.v",
            "eits_p10_clk_rst.v": fpga_dir / "src/rtl_p10/eits_p10_clk_rst.v",
            "eits_soc_p10.sdc": fpga_dir / "src/constraints/eits_soc_p10.sdc",
            "eits_soc_p10.cst": fpga_dir / "src/constraints/eits_soc_p10.cst",
        }
        if all(p.is_file() for p in stage_files.values()):
            sha_lines = []
            for name, src_p in stage_files.items():
                shutil.copy2(src_p, stage_src / name)
                sha_lines.append(f"{sha256_file(src_p)}  src/{name}\n")
            (stage_dir / "inputs.sha256").write_text("".join(sha_lines))
            cmd.extend(["--stage", str(stage_dir), "--netlist", str(vg_file)])
            use_stage = True
    cmd.extend([str(pnr_log), str(tr_file), str(bitstream_for_check)])
    c_info["command"] = " ".join(cmd)
    c_info["used_shared_stage"] = use_stage
    if not use_stage:
        print("  NOTE: No .vg available; running check_p10_route.py without --stage (dedicated-PLL default mode).")
    proc = subprocess.run(cmd, capture_output=True, text=True)
    route_log_out = out_dir / "check_p10_route.log"
    combined = proc.stdout + (("\n--- STDERR ---\n" + proc.stderr) if proc.stderr else "")
    route_log_out.write_text(combined)
    c_info["returncode"] = proc.returncode
    c_info["log_path"] = str(route_log_out)
    for ln in proc.stdout.splitlines():
        print(f"  | {ln}")
    if proc.stderr.strip():
        for ln in proc.stderr.splitlines():
            print(f"  ! {ln}")
    if proc.returncode != 0 or "ROUTE_STA_D1: PASS" not in proc.stdout:
        c_errors.append(f"check_p10_route.py failed (rc={proc.returncode}); see {route_log_out}")

c_status = "PASS" if not c_errors else "FAIL"
results["checks"]["c_route_sta"] = {"status": c_status, "info": c_info, "errors": c_errors}
for err in c_errors:
    print(f"  FAIL: {err}")
print(f"  => CHECK (c): {c_status}")

# ==============================================================================
# CHECK (d): AHB64 Request-Bundle Post-Route Timing (360 ddr_hclk -> clk_x1 paths)
# ==============================================================================
print("\n[CHECK (d)] AHB64 Request-Bundle Timing (measure_bundle.py, 360 ddr_hclk -> clk_x1 paths)")
d_errors = []
d_info = {}

bundle_out = out_dir / "bundle_timing"
missing_bundle_inputs = [
    f"{name}={path}"
    for name, path in (("vg", vg_file), ("vo", vo_file), ("sdf", sdf_file), ("tr", tr_file))
    if not path.is_file()
]

if missing_bundle_inputs:
    msg = f"Missing inputs for measure_bundle.py: {', '.join(missing_bundle_inputs)}"
    d_info["missing_inputs"] = missing_bundle_inputs
    if mode == "archive" and not vg_file.is_file():
        print(f"  BLOCKED (archive missing .vg): {msg}")
        archived_sum = pnr_dir / "bundle_out" / "bundle_summary.json"
        if archived_sum.is_file():
            d_info["archived_reference_summary"] = json.loads(archived_sum.read_text())
            ref = d_info["archived_reference_summary"]
            print(
                f"  Archived reference ({archived_sum.name}): "
                f"pairs={ref.get('physical_direct_pairs')}, "
                f"vo_verified={ref.get('postroute_model_verified')}, "
                f"sdf_measured={ref.get('sdf_clock_control_and_setup')}, "
                f"min_margin_ns={ref.get('min_sdf_corner_margin_before_uncertainty_ns')}"
            )
        d_errors.append(msg + " (pass --vg <matching_eits_soc_top_p10.vg> to run live measure_bundle.py)")
        d_status = "BLOCKED"
    else:
        d_errors.append(msg)
        d_status = "FAIL"
else:
    cmd = [
        sys.executable,
        "-B",
        str(measure_bundle_py),
        "--vg", str(vg_file),
        "--vo", str(vo_file),
        "--sdf", str(sdf_file),
        "--tr", str(tr_file),
        "--out", str(bundle_out),
    ]
    d_info["command"] = " ".join(cmd)
    proc = subprocess.run(cmd, capture_output=True, text=True)
    bundle_log_out = out_dir / "measure_bundle.log"
    bundle_log_out.write_text(proc.stdout + (("\n--- STDERR ---\n" + proc.stderr) if proc.stderr else ""))
    d_info["returncode"] = proc.returncode
    d_info["log_path"] = str(bundle_log_out)

    summary_json = bundle_out / "bundle_summary.json"
    if summary_json.is_file():
        bsum = json.loads(summary_json.read_text())
        d_info["bundle_summary"] = {
            "logical": bsum.get("logical"),
            "physical_direct_pairs": bsum.get("physical_direct_pairs"),
            "postroute_model_verified": bsum.get("postroute_model_verified"),
            "sdf_annotated_data": bsum.get("sdf_annotated_data"),
            "sdf_annotated_setup": bsum.get("sdf_annotated_setup"),
            "sdf_clock_control_and_setup": bsum.get("sdf_clock_control_and_setup"),
            "min_sdf_corner_margin_before_uncertainty_ns": bsum.get("min_sdf_corner_margin_before_uncertainty_ns"),
            "status": bsum.get("status"),
        }
        print(
            f"  Bundle Timing  : logical={bsum.get('logical')}  direct={bsum.get('physical_direct_pairs')}  "
            f"vo_verified={bsum.get('postroute_model_verified')}  "
            f"sdf_full={bsum.get('sdf_clock_control_and_setup')}  "
            f"min_margin={bsum.get('min_sdf_corner_margin_before_uncertainty_ns')} ns"
        )
        print(f"  Audit Note     : {bsum.get('status')}")
        if bsum.get("physical_direct_pairs") != 360:
            d_errors.append(f"Expected 360 physical_direct_pairs, got {bsum.get('physical_direct_pairs')}")
        if bsum.get("postroute_model_verified") != 360:
            d_errors.append(f"Expected 360 postroute_model_verified, got {bsum.get('postroute_model_verified')}")
        if bsum.get("sdf_clock_control_and_setup") != 360:
            d_errors.append(f"Expected 360 sdf_clock_control_and_setup, got {bsum.get('sdf_clock_control_and_setup')}")
        margin = bsum.get("min_sdf_corner_margin_before_uncertainty_ns")
        if margin is None or margin <= 0:
            d_errors.append(f"Non-positive bundle corner margin: {margin} ns")
    else:
        d_errors.append(f"measure_bundle.py did not produce {summary_json}")

    if proc.returncode != 0:
        d_errors.append(f"measure_bundle.py exited rc={proc.returncode}; see {bundle_log_out}")
    d_status = "PASS" if not d_errors else "FAIL"

results["checks"]["d_bundle_timing"] = {"status": d_status, "info": d_info, "errors": d_errors}
for err in d_errors:
    print(f"  {d_status}: {err}")
print(f"  => CHECK (d): {d_status}")

# ==============================================================================
# Overall Verdict
# ==============================================================================
all_pass = all(v["status"] == "PASS" for v in results["checks"].values())
results["overall"] = "GATE_D1_SIGNOFF: PASS" if all_pass else "GATE_D1_SIGNOFF: FAIL"

summary_out = out_dir / "d1_signoff_summary.json"
summary_out.write_text(json.dumps(results, indent=2) + "\n")

print("\n================================================================================")
print("SUMMARY")
print("================================================================================")
for key, label in (
    ("a_syn_provenance", "(a) Synthesis BSRAM=212 & d1_21e provenance"),
    ("b_pnr_report",     "(b) PnR 0 unrouted, PRIMARY 8/8, BSRAM=264/340"),
    ("c_route_sta",      "(c) Route & STA (check_p10_route.py)"),
    ("d_bundle_timing",  "(d) Bundle timing 360 paths (measure_bundle.py)"),
):
    print(f"  {label:<48} : {results['checks'][key]['status']}")
print("--------------------------------------------------------------------------------")
print(f"  OVERALL : {results['overall']}")
print(f"  Summary : {summary_out}")
print("================================================================================")

sys.exit(0 if all_pass else 1)
PYEOF
