#!/usr/bin/env bash
# flash_tang138k.sh — Auditable, dry-run-by-default SPI Flash / SRAM programming wrapper
# for EyeInTheSky (SoC_Camera_AI) on Sipeed Tang Mega 138K Pro Dock (GW5AST-LV138FPG676AC1/I0 rev B).
#
# HARD_RULES.md SAFETY GUARDRAIL:
#   * Defaults STRICTLY to --dry-run (validates files, verifies SHA-256 manifest, prints exact
#     programmer commands and Flash offsets WITHOUT touching USB/JTAG or hardware).
#   * Requires EXPLICIT --confirm-flash to actually invoke programmer_cli or openFPGALoader.
#
# Supports BOTH:
#   * Gowin programmer_cli (/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/Programmer/bin/programmer_cli)
#   * openFPGALoader       (/opt/homebrew/bin/openFPGALoader)
#
# Supports BOTH bring-up phases:
#   * Phase A (--phase a): V2B safe smoke baseline (eits_soc.{fs,bin} @ 0x000000 + eits_smoke_v2.bin @ 0x600000)
#   * Phase B (--phase b): P10 live AI demo (eits_soc_top_p10.{fs,bin} @ 0x000000 + eits_ae350_p10.bin @ 0x600000
#                          + optional standalone XIP bundles program.bundle @ 0x700000 & records.bundle @ 0x780000)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
FPGA_DIR="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
PACK_PY="$SCRIPT_DIR/pack_p10_flash.py"

GOWIN_CLI_DEFAULT="${GOWIN_PROGRAMMER_CLI:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/Programmer/bin/programmer_cli}"
OFL_BIN_DEFAULT="${OPENFPGALOADER_BIN:-/opt/homebrew/bin/openFPGALoader}"

PHASE=""
TOOL="gowin"
STRATEGY="partitions"
SRAM_ONLY=0
DRY_RUN=1
CONFIRM_FLASH=0
PACK_DIR=""
BITSTREAM_FS=""
BITSTREAM_BIN=""
FIRMWARE_BIN=""
PROGRAM_BUNDLE=""
RECORDS_BUNDLE=""
GOWIN_DEVICE="GW5AST-138B"
GOWIN_CABLE="Gowin USB Cable(FT2CH)"
GOWIN_FREQ="2.5MHz"
OFL_BOARD="tangmega138k"
PROGRAMMER_BIN=""

usage() {
    cat <<'EOF'
Usage: flash_tang138k.sh --phase a|b [OPTIONS]

Required:
  --phase a|b                 a = Phase A (V2B safe smoke baseline)
                              b = Phase B (P10 live AI demo)

Input sources (use --pack-dir [recommended] OR explicit file paths):
  --pack-dir <dir>            Directory produced by pack_p10_flash.py (verified via SHA-256 + CRC-32 + round-trip)
  --fs <file.fs>              Explicit Gowin .fs bitstream (recommended for op 54 / SRAM op 2)
  --bitstream <file.bin>      Explicit compressed .bin bitstream (used if --fs omitted or merged mode)
  --firmware <file.bin>       Explicit firmware .bin (0x600000)
  --program-bundle <file>     Explicit program.bundle (0x700000, Phase B standalone Flash boot)
  --records-bundle <file>     Explicit records.bundle (0x780000, Phase B standalone Flash boot)

Programmer & strategy options:
  --tool gowin|openfpgaloader Programmer backend (default: gowin)
  --programmer-bin <path>     Override programmer binary path
  --strategy partitions|merged
                              partitions (default): flash each partition at its exact Flash offset
                              merged: flash single eits_<mode>_spi_flash_merged.bin @ 0x000000
  --sram-only                 Safe mode: flash FW (+ bundles) to SPI Flash, load bitstream to volatile SRAM only
                              (does NOT overwrite existing SPI Flash bitstream at 0x000000; requires .fs!)
  --cable <name>              Gowin programmer_cli cable (default: "Gowin USB Cable(FT2CH)")
  --freq <rate>               Gowin programmer_cli JTAG frequency (default: 2.5MHz)
  --board <id>                openFPGALoader board id (default: tangmega138k)

Safety guardrail:
  --dry-run                   Default! Validates files/manifests and prints exact commands without touching hardware.
  --confirm-flash             REQUIRED to actually execute programmer commands against physical USB/JTAG hardware.
  -h, --help                  Show this help.

Examples:
  # Phase A (V2B smoke) dry-run using packed directory:
  ./SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh --phase a --pack-dir <v2b_pack_dir> --tool gowin

  # Phase B (P10 standalone Flash) dry-run with openFPGALoader:
  ./SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh --phase b --pack-dir <p10_pack_dir> --tool openfpgaloader

  # Phase B safest SRAM-only bring-up (explicit hardware authorization required):
  ./SoC_Camera_AI_FPGA/tools/bringup/flash_tang138k.sh --phase b --pack-dir <p10_pack_dir> --sram-only --confirm-flash
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --phase)
            [[ $# -ge 2 ]] || { echo "ERROR: --phase requires a|b" >&2; exit 2; }
            PHASE="$(echo "$2" | tr '[:upper:]' '[:lower:]')"; shift 2 ;;
        --pack-dir)
            [[ $# -ge 2 ]] || { echo "ERROR: --pack-dir requires a path" >&2; exit 2; }
            PACK_DIR="$2"; shift 2 ;;
        --fs)
            [[ $# -ge 2 ]] || { echo "ERROR: --fs requires a path" >&2; exit 2; }
            BITSTREAM_FS="$2"; shift 2 ;;
        --bitstream)
            [[ $# -ge 2 ]] || { echo "ERROR: --bitstream requires a path" >&2; exit 2; }
            BITSTREAM_BIN="$2"; shift 2 ;;
        --firmware)
            [[ $# -ge 2 ]] || { echo "ERROR: --firmware requires a path" >&2; exit 2; }
            FIRMWARE_BIN="$2"; shift 2 ;;
        --program-bundle)
            [[ $# -ge 2 ]] || { echo "ERROR: --program-bundle requires a path" >&2; exit 2; }
            PROGRAM_BUNDLE="$2"; shift 2 ;;
        --records-bundle)
            [[ $# -ge 2 ]] || { echo "ERROR: --records-bundle requires a path" >&2; exit 2; }
            RECORDS_BUNDLE="$2"; shift 2 ;;
        --tool)
            [[ $# -ge 2 ]] || { echo "ERROR: --tool requires gowin|openfpgaloader" >&2; exit 2; }
            TOOL="$(echo "$2" | tr '[:upper:]' '[:lower:]')"; shift 2 ;;
        --programmer-bin)
            [[ $# -ge 2 ]] || { echo "ERROR: --programmer-bin requires a path" >&2; exit 2; }
            PROGRAMMER_BIN="$2"; shift 2 ;;
        --strategy)
            [[ $# -ge 2 ]] || { echo "ERROR: --strategy requires partitions|merged" >&2; exit 2; }
            STRATEGY="$(echo "$2" | tr '[:upper:]' '[:lower:]')"; shift 2 ;;
        --sram-only)
            SRAM_ONLY=1; shift ;;
        --cable)
            [[ $# -ge 2 ]] || { echo "ERROR: --cable requires a string" >&2; exit 2; }
            GOWIN_CABLE="$2"; shift 2 ;;
        --freq)
            [[ $# -ge 2 ]] || { echo "ERROR: --freq requires a value" >&2; exit 2; }
            GOWIN_FREQ="$2"; shift 2 ;;
        --board)
            [[ $# -ge 2 ]] || { echo "ERROR: --board requires a board id" >&2; exit 2; }
            OFL_BOARD="$2"; shift 2 ;;
        --dry-run)
            DRY_RUN=1; CONFIRM_FLASH=0; shift ;;
        --confirm-flash)
            DRY_RUN=0; CONFIRM_FLASH=1; shift ;;
        -h|--help)
            usage; exit 0 ;;
        *)
            echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
    esac
done

if [[ "$PHASE" != "a" && "$PHASE" != "b" ]]; then
    echo "ERROR: --phase a (V2B smoke) or --phase b (P10 demo) is required." >&2
    usage >&2
    exit 2
fi

if [[ "$TOOL" != "gowin" && "$TOOL" != "openfpgaloader" ]]; then
    echo "ERROR: --tool must be 'gowin' or 'openfpgaloader' (got '$TOOL')." >&2
    exit 2
fi

if [[ "$STRATEGY" != "partitions" && "$STRATEGY" != "merged" ]]; then
    echo "ERROR: --strategy must be 'partitions' or 'merged' (got '$STRATEGY')." >&2
    exit 2
fi

if [[ "$SRAM_ONLY" -eq 1 && "$STRATEGY" == "merged" ]]; then
    echo "ERROR: --sram-only cannot be combined with --strategy merged." >&2
    exit 2
fi

if [[ -z "$PROGRAMMER_BIN" ]]; then
    if [[ "$TOOL" == "gowin" ]]; then
        PROGRAMMER_BIN="$GOWIN_CLI_DEFAULT"
    else
        PROGRAMMER_BIN="$OFL_BIN_DEFAULT"
    fi
fi

PYTHON_BIN="${PYTHON:-python3}"

# Defaults for direct Phase A invocation without --pack-dir
if [[ -z "$PACK_DIR" && "$PHASE" == "a" ]]; then
    [[ -z "$BITSTREAM_FS" ]] && BITSTREAM_FS="$FPGA_DIR/src/board/eits_soc.fs"
    [[ -z "$BITSTREAM_BIN" ]] && BITSTREAM_BIN="$FPGA_DIR/src/board/eits_soc.bin"
    [[ -z "$FIRMWARE_BIN" ]] && FIRMWARE_BIN="$FPGA_DIR/src/board/eits_smoke_v2.bin"
fi

if [[ -n "$PACK_DIR" ]]; then
    if [[ ! -d "$PACK_DIR" ]]; then
        echo "ERROR: --pack-dir not found: $PACK_DIR" >&2
        exit 1
    fi
    PACK_DIR="$(cd "$PACK_DIR" && pwd -P)"
fi

# Generate and validate exact flash plan in Python (also verifies manifest if --pack-dir is used)
PLAN_FILE="$(mktemp "${TMPDIR:-/tmp}/eits_flash_plan.XXXXXX")"
trap 'rm -f "$PLAN_FILE"' EXIT

"$PYTHON_BIN" -B - \
    "$PACK_PY" "$PHASE" "$TOOL" "$PROGRAMMER_BIN" "$STRATEGY" "$SRAM_ONLY" \
    "$PACK_DIR" "$BITSTREAM_FS" "$BITSTREAM_BIN" "$FIRMWARE_BIN" \
    "$PROGRAM_BUNDLE" "$RECORDS_BUNDLE" "$GOWIN_DEVICE" "$GOWIN_CABLE" \
    "$GOWIN_FREQ" "$OFL_BOARD" "$PLAN_FILE" <<'PYEOF'
import hashlib
import json
import os
import shlex
import subprocess
import sys
from pathlib import Path

(
    pack_py_s,
    phase,
    tool,
    prog_bin,
    strategy,
    sram_only_s,
    pack_dir_s,
    fs_s,
    bs_bin_s,
    fw_bin_s,
    pb_s,
    rb_s,
    gowin_dev,
    gowin_cable,
    gowin_freq,
    ofl_board,
    plan_file_s,
) = sys.argv[1:]

sram_only = (sram_only_s == "1")
expected_mode = "v2b" if phase == "a" else "p10"

def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with p.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

def require_file(path_str: str, label: str) -> Path:
    p = Path(path_str)
    if not p.is_file() or p.stat().st_size == 0:
        raise SystemExit(f"FLASH_TANG138K: ERROR: missing or empty {label}: {p}")
    return p.resolve()

# Resolve inputs either from verified --pack-dir or direct flags
merged_bin = None
fs_path = Path(fs_s).resolve() if fs_s else None
parts = []  # list of dict(name, offset_hex, path, size, sha256)

if pack_dir_s:
    pack_dir = Path(pack_dir_s)
    # Strictly verify packed directory via pack_p10_flash.py --verify
    vproc = subprocess.run([sys.executable, "-B", pack_py_s, "--verify", str(pack_dir)], capture_output=True, text=True)
    if vproc.returncode != 0:
        sys.stderr.write(vproc.stdout)
        sys.stderr.write(vproc.stderr)
        raise SystemExit(f"FLASH_TANG138K: ERROR: pack manifest verification FAILED for {pack_dir}")
    print(f"[VERIFY] {vproc.stdout.strip()}")

    mf = json.loads((pack_dir / "flash_manifest.json").read_text(encoding="utf-8"))
    if mf.get("mode") != expected_mode:
        raise SystemExit(
            f"FLASH_TANG138K: ERROR: phase mismatch! --phase {phase} expects mode='{expected_mode}', "
            f"but {pack_dir}/flash_manifest.json has mode='{mf.get('mode')}'"
        )
    merged_bin = require_file(str(pack_dir / mf["merged_image"]["file"]), "merged SPI flash image")
    if fs_path is None and mf.get("bitstream_fs") and mf["bitstream_fs"].get("source_path"):
        cand_fs = Path(mf["bitstream_fs"]["source_path"])
        if cand_fs.is_file():
            # Verify .fs SHA-256 matches manifest!
            got_fs_sha = sha256_file(cand_fs)
            if got_fs_sha != mf["bitstream_fs"]["sha256"]:
                raise SystemExit(
                    f"FLASH_TANG138K: ERROR: .fs SHA-256 drifted since packing! "
                    f"disk={got_fs_sha[:12]} != manifest={mf['bitstream_fs']['sha256'][:12]}"
                )
            fs_path = cand_fs.resolve()
    for mp in mf["partitions"]:
        pp = require_file(str(pack_dir / mp["file"]), f"partition {mp['name']}")
        parts.append({
            "name": mp["name"],
            "offset": mp["offset"],
            "offset_hex": mp["offset_hex"],
            "xip_addr_hex": mp.get("xip_addr_hex") or "-",
            "path": str(pp),
            "size": mp["size_bytes"],
            "sha256": mp["sha256"],
        })
else:
    if strategy == "merged":
        raise SystemExit("FLASH_TANG138K: ERROR: --strategy merged requires --pack-dir")
    if not fw_bin_s or (not fs_s and not bs_bin_s):
        raise SystemExit("FLASH_TANG138K: ERROR: direct mode requires --firmware and (--fs or --bitstream)")
    if phase == "a" and (pb_s or rb_s):
        raise SystemExit("FLASH_TANG138K: ERROR: Phase A (V2B) does not take P10 bundles")
    if bool(pb_s) != bool(rb_s):
        raise SystemExit("FLASH_TANG138K: ERROR: must provide BOTH --program-bundle and --records-bundle (or neither)")

    if fs_s:
        fs_path = require_file(fs_s, "bitstream .fs")
    if bs_bin_s:
        bp = require_file(bs_bin_s, "bitstream .bin")
        if bp.stat().st_size > 0x600000:
            raise SystemExit(f"FLASH_TANG138K: ERROR: bitstream .bin {bp.stat().st_size} B > 6 MiB limit")
        parts.append({
            "name": "bitstream",
            "offset": 0x000000,
            "offset_hex": "0x000000",
            "xip_addr_hex": "-",
            "path": str(bp),
            "size": bp.stat().st_size,
            "sha256": sha256_file(bp),
        })
    else:
        parts.append({
            "name": "bitstream",
            "offset": 0x000000,
            "offset_hex": "0x000000",
            "xip_addr_hex": "-",
            "path": str(fs_path),
            "size": fs_path.stat().st_size,
            "sha256": sha256_file(fs_path),
        })

    fw = require_file(fw_bin_s, "firmware .bin")
    if fw.stat().st_size > 0x010000:
        raise SystemExit(f"FLASH_TANG138K: ERROR: firmware {fw.stat().st_size} B > 64 KiB XIP limit")
    parts.append({
        "name": "firmware",
        "offset": 0x600000,
        "offset_hex": "0x600000",
        "xip_addr_hex": "0x80000000",
        "path": str(fw),
        "size": fw.stat().st_size,
        "sha256": sha256_file(fw),
    })

    if pb_s and rb_s:
        pb = require_file(pb_s, "program.bundle")
        rb = require_file(rb_s, "records.bundle")
        if pb.stat().st_size > 0x080000:
            raise SystemExit(f"FLASH_TANG138K: ERROR: program.bundle {pb.stat().st_size} B > 512 KiB budget")
        if rb.stat().st_size > 0x080000:
            raise SystemExit(f"FLASH_TANG138K: ERROR: records.bundle {rb.stat().st_size} B > 512 KiB budget")
        parts.append({
            "name": "program_bundle",
            "offset": 0x700000,
            "offset_hex": "0x700000",
            "xip_addr_hex": "0x80100000",
            "path": str(pb),
            "size": pb.stat().st_size,
            "sha256": sha256_file(pb),
        })
        parts.append({
            "name": "records_bundle",
            "offset": 0x780000,
            "offset_hex": "0x780000",
            "xip_addr_hex": "0x80180000",
            "path": str(rb),
            "size": rb.stat().st_size,
            "sha256": sha256_file(rb),
        })

if sram_only and fs_path is None:
    raise SystemExit("FLASH_TANG138K: ERROR: --sram-only requires a verified .fs bitstream (--fs or .fs in pack manifest)")

# Check programmer binary existence (informational in dry-run, required for confirm-flash)
prog_exists = os.path.isfile(prog_bin) and os.access(prog_bin, os.X_OK)

# Build exact command sequence
steps = []  # list of dict(desc, offset_hex, argv, note)

def gowin_base():
    return [prog_bin, "--device", gowin_dev, "--cable", gowin_cable, "--frequency", gowin_freq]

if strategy == "merged":
    if tool == "gowin":
        steps.append({
            "desc": f"Flash merged SPI image ({merged_bin.name}) to 0x000000 (exFlash C Bin Erase,Program,Verify Arora V)",
            "offset_hex": "0x000000",
            "argv": gowin_base() + ["--operation_index", "56", "--mcuFile", str(merged_bin), "--spiaddr", "0x000000"],
            "note": "WARNING: Raw .bin bitstream at 0x000000 is [CHUA KIEM] on board; --strategy partitions with .fs op 54 is primary.",
        })
    else:
        steps.append({
            "desc": f"Flash merged SPI image ({merged_bin.name}) to 0x000000 via openFPGALoader",
            "offset_hex": "0x000000",
            "argv": [prog_bin, "-b", ofl_board, "-f", "--external-flash", "--verify", "--file-type", "bin", "-o", "0x000000", str(merged_bin)],
            "note": "WARNING: openFPGALoader tangmega138k on Pro Dock + raw .bin at 0x000000 is [CHUA KIEM]; verify JTAG first.",
        })
else:
    bs_part = next(p for p in parts if p["name"] == "bitstream")
    data_parts = [p for p in parts if p["name"] != "bitstream"]

    def append_data_steps():
        for dp in data_parts:
            if tool == "gowin":
                steps.append({
                    "desc": f"Flash {dp['name']} ({dp['size']} B) -> SPI {dp['offset_hex']} (XIP {dp['xip_addr_hex']})",
                    "offset_hex": dp["offset_hex"],
                    "argv": gowin_base() + ["--operation_index", "56", "--mcuFile", dp["path"], "--spiaddr", dp["offset_hex"]],
                    "note": "exFlash C Bin Erase,Program,Verify Arora V",
                })
            else:
                steps.append({
                    "desc": f"Flash {dp['name']} ({dp['size']} B) -> SPI {dp['offset_hex']} (XIP {dp['xip_addr_hex']})",
                    "offset_hex": dp["offset_hex"],
                    "argv": [prog_bin, "-b", ofl_board, "-f", "--external-flash", "--verify", "--file-type", "bin", "-o", dp["offset_hex"], dp["path"]],
                    "note": "openFPGALoader external SPI Flash write + verify",
                })

    if sram_only:
        # SRAM-only mode: flash FW (+ optional bundles) to SPI Flash FIRST, then load volatile SRAM LAST
        # so AE350 immediately boots valid FW/bundles without overwriting SPI Flash 0x000000.
        append_data_steps()
        if tool == "gowin":
            steps.append({
                "desc": f"Load bitstream ({fs_path.name}) into volatile SRAM (preserves SPI Flash 0x000000)",
                "offset_hex": "SRAM",
                "argv": gowin_base() + ["--operation_index", "2", "--fsFile", str(fs_path)],
                "note": "SRAM Program — AE350 immediately boots XIP firmware from SPI 0x600000",
            })
        else:
            steps.append({
                "desc": f"Load bitstream ({fs_path.name}) into volatile SRAM via openFPGALoader",
                "offset_hex": "SRAM",
                "argv": [prog_bin, "-b", ofl_board, "-m", str(fs_path)],
                "note": "SRAM write — preserves SPI Flash 0x000000",
            })
    else:
        # Persistent SPI Flash mode (BRINGUP.md §3.2): flash bitstream @ 0x000000 FIRST, then FW @ 0x600000
        # and optional bundles @ 0x700000 / 0x780000 AFTER, so an .fs flash erase at 0x000000 can never wipe 0x600000+.
        if fs_path is not None:
            if tool == "gowin":
                steps.append({
                    "desc": f"Flash FPGA bitstream ({fs_path.name}) -> SPI 0x000000 (exFlash Erase,Program,Verify Arora V)",
                    "offset_hex": "0x000000",
                    "argv": gowin_base() + ["--operation_index", "54", "--fsFile", str(fs_path)],
                    "note": "Primary proven Gowin Arora V .fs flow (flashed FIRST per BRINGUP.md §3.2)",
                })
            else:
                steps.append({
                    "desc": f"Flash FPGA bitstream ({fs_path.name}) -> SPI 0x000000 via openFPGALoader",
                    "offset_hex": "0x000000",
                    "argv": [prog_bin, "-b", ofl_board, "-f", "--external-flash", "--verify", str(fs_path)],
                    "note": "openFPGALoader external SPI Flash .fs write + verify (flashed FIRST per BRINGUP.md §3.2)",
                })
        else:
            if tool == "gowin":
                steps.append({
                    "desc": f"Flash compressed bitstream .bin ({bs_part['size']} B) -> SPI 0x000000",
                    "offset_hex": "0x000000",
                    "argv": gowin_base() + ["--operation_index", "56", "--mcuFile", bs_part["path"], "--spiaddr", "0x000000"],
                    "note": "WARNING: Raw .bin at 0x000000 is [CHUA KIEM]; pass --fs for proven op 54 flow",
                })
            else:
                steps.append({
                    "desc": f"Flash compressed bitstream .bin ({bs_part['size']} B) -> SPI 0x000000 via openFPGALoader",
                    "offset_hex": "0x000000",
                    "argv": [prog_bin, "-b", ofl_board, "-f", "--external-flash", "--verify", "--file-type", "bin", "-o", "0x000000", bs_part["path"]],
                    "note": "WARNING: Raw .bin at 0x000000 is [CHUA KIEM]",
                })
        append_data_steps()

plan = {
    "phase": phase,
    "mode": expected_mode,
    "tool": tool,
    "programmer_bin": prog_bin,
    "programmer_exists": prog_exists,
    "strategy": strategy,
    "sram_only": sram_only,
    "partitions": parts,
    "fs_path": str(fs_path) if fs_path else None,
    "merged_bin": str(merged_bin) if merged_bin else None,
    "steps": steps,
}
Path(plan_file_s).write_text(json.dumps(plan, indent=2) + "\n", encoding="utf-8")

print("================================================================================")
print(f"EyeInTheSky Tang Mega 138K Pro Dock — Flash Plan (Phase {phase.upper()} / {expected_mode.upper()})")
print("================================================================================")
print(f"Programmer tool : {tool} ({prog_bin}) [executable={prog_exists}]")
print(f"Strategy        : {strategy} (sram_only={sram_only})")
if fs_path:
    print(f"Verified .fs    : {fs_path}")
print("\nValidated Flash Partitions:")
print(f"  {'Partition':<16} {'Offset':<10} {'XIP Addr':<12} {'Size (B)':<12} {'SHA-256 (first 16)'}")
print("  " + "-" * 72)
for p in parts:
    print(f"  {p['name']:<16} {p['offset_hex']:<10} {p['xip_addr_hex']:<12} {p['size']:<12} {p['sha256'][:16]}...")

print("\nPlanned Commands (exact argv):")
for idx, st in enumerate(steps, 1):
    print(f"  Step {idx} [{st['offset_hex']}]: {st['desc']}")
    print(f"    $ {shlex.join(st['argv'])}")
    if st.get("note"):
        print(f"    # {st['note']}")
print("================================================================================")
PYEOF

if [[ "$DRY_RUN" -eq 1 || "$CONFIRM_FLASH" -ne 1 ]]; then
    echo "[DRY-RUN] No USB/JTAG hardware was accessed and no programmer was invoked."
    echo "[DRY-RUN] Pre-flash bench checklist: 12V DC5521 polarity verified | Dock LCD J20 DISCONNECTED |"
    echo "          Bank 2/4/5 VCCIO=3.3V DMM checked | SW1 both poles ON/CLOSED | SW3 unpressed | J23 unloaded."
    echo "[DRY-RUN] Re-run with --confirm-flash (after explicit hardware authorization) to execute."
    echo "FLASH_TANG138K: DRY-RUN PASS"
    exit 0
fi

# Confirmed physical execution path (only reached when --confirm-flash is explicitly supplied)
if [[ ! -x "$PROGRAMMER_BIN" ]]; then
    echo "FLASH_TANG138K: BLOCKED: programmer binary not executable: $PROGRAMMER_BIN" >&2
    exit 3
fi

echo "[CONFIRM-FLASH] Executing planned programmer commands against hardware..."
"$PYTHON_BIN" -B - "$PLAN_FILE" <<'PYEOF'
import json, shlex, subprocess, sys
from pathlib import Path

plan = json.loads(Path(sys.argv[1]).read_text(encoding="utf-8"))
for idx, st in enumerate(plan["steps"], 1):
    print(f"\n[EXEC {idx}/{len(plan['steps'])}] {st['desc']}")
    print(f"$ {shlex.join(st['argv'])}")
    rc = subprocess.call(st["argv"])
    if rc != 0:
        raise SystemExit(f"FLASH_TANG138K: FAIL at step {idx} (rc={rc})")
print("\nFLASH_TANG138K: ALL STEPS COMPLETED SUCCESSFULLY")
if not plan["sram_only"]:
    print("NEXT STEP: Power-cycle Tang Mega 138K Pro Dock (unplug 12V, wait 3s, reconnect 12V) so MSPI boots new SPI Flash.")
PYEOF
