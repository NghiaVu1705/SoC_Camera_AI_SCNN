#!/bin/sh
# run_build_p10.sh - whole-chip Gowin build of eits_soc_top_p10 (P10, RTL Plan P11-09).
#
# Builds a FLAT source directory in /tmp (paths without spaces, the Gowin tools are sensitive to
# them), then runs build_p10_soc.tcl with gw_sh.  The source set is
#   (a) the real-RTL closure of eits_soc_top_p10 as resolved by Verification/soc_sim/run_p10_top_elab.sh
#       --list p10c (tag R; the M entries are the simulation stand-ins for the vendor IP and are
#       replaced by the real IP files of src/build_src, which is read-only and identical to the V2B
#       flat set), and
#   (b) the nine vendor-IP provider files of src/build_src plus pll_init.v.
# Nothing in the package is written except the text reports copied to impl_p10/<stamp>/ (when
# --keep is given).  The bitstream stays in the build directory and is never loaded.
#
# Usage: run_build_p10.sh [--prepare | --syn] [--keep] [--stamp <s>]
#   --prepare    stage and hash build inputs without running Gowin
#   --syn        synthesis only (fast area/timing estimate, no P&R)
#   --keep       copy the text reports/logs to impl_p10/<stamp>/
#   --stamp <s>  use this stamp instead of the current date/time
#
# Environment: GOWIN (Gowin EDA root), EITS_SRC (src tree), BUILD_ROOT (default /tmp/eits_p10_build),
#              GOWIN_TIMEOUT (optional GNU timeout duration, for example 90m).
# A full build returns 0 only if route, bitstream generation and the D1 STA gate succeed.
set -u

FPGA=$(cd "$(dirname "$0")" && pwd)          # SoC_Camera_AI_FPGA
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
SRC=${EITS_SRC:-$FPGA/src}
BUILD_ROOT=${BUILD_ROOT:-/tmp/eits_p10_build}
STAMP=
STAGE=all
KEEP=0

while [ $# -gt 0 ]; do
    case "$1" in
        --prepare) STAGE=prepare ;;
        --syn)   STAGE=syn ;;
        --keep)  KEEP=1 ;;
        --stamp) shift; [ $# -gt 0 ] || exit 2; STAMP=$1 ;;
        -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
        *) echo "run_build_p10.sh: unknown option $1" >&2; exit 2 ;;
    esac
    shift
done

[ "$STAGE" = prepare ] || [ -x "$GOWIN/bin/gw_sh" ] || {
    echo "BLOCKED: $GOWIN/bin/gw_sh not found" >&2; exit 4; }
[ -d "$SRC/rtl_p10" ]     || { echo "BLOCKED: $SRC/rtl_p10 not found" >&2; exit 4; }

case "$BUILD_ROOT" in
    /*) ;;
    *) echo "run_build_p10: BUILD_ROOT must be absolute" >&2; exit 2 ;;
esac
case "$BUILD_ROOT" in
    *[[:space:]]*) echo "run_build_p10: BUILD_ROOT must not contain whitespace" >&2; exit 2 ;;
esac
mkdir -p "$BUILD_ROOT" || exit 2
if [ -z "$STAMP" ]; then
    BD=$(mktemp -d "$BUILD_ROOT/$(TZ=Asia/Ho_Chi_Minh date +%Y%m%d_%H%M%S).XXXXXX") || exit 2
    STAMP=${BD##*/}
else
    case "$STAMP" in
        .|..|*[!A-Za-z0-9_.-]*) echo "run_build_p10: invalid stamp" >&2; exit 2 ;;
    esac
    BD=$BUILD_ROOT/$STAMP
    mkdir "$BD" || exit 2
fi
if [ "$KEEP" = 1 ]; then
    mkdir -p "$FPGA/impl_p10" || exit 2
    OUT=$FPGA/impl_p10/$STAMP
    mkdir "$OUT" || exit 2
fi
mkdir "$BD/src" "$BD/proj" || exit 2

echo "== P10 build $STAMP stage=$STAGE"
echo "== build dir: $BD"

# ---------------------------------------------------------------- (a) real-RTL closure
LIST=$BD/closure.list
EITS_SRC="$SRC" EITS_P10_SHELLDIR= EITS_P10_FORCE_SHELL= MUTDIR= \
    "$FPGA/Verification/soc_sim/run_p10_top_elab.sh" --list p10c > "$LIST" 2>"$BD/closure.err" || {
    echo "run_build_p10: closure listing failed" >&2; cat "$BD/closure.err" >&2; exit 3; }
awk -F'\t' '$1=="R"{print $2}' "$LIST" > "$BD/rtl.files"
NR=$(wc -l < "$BD/rtl.files" | tr -d ' ')
echo "== closure: $NR real RTL files"

i=0
SKIP="eits_p10_sim_prim.v"   # simulation-only DPB/SP models: never synthesised (Gowin maps the primitives)
while IFS= read -r f; do
    [ -f "$f" ] || { echo "run_build_p10: missing source $f" >&2; exit 3; }
    b=$(basename "$f")
    if [ "$b" = "$SKIP" ]; then
        echo "== skipped simulation-only model $b"
        continue
    fi
    if [ -e "$BD/src/$b" ]; then
        echo "run_build_p10: duplicate basename $b" >&2; exit 3
    fi
    cp "$f" "$BD/src/$b" || exit 3
    i=$((i+1))
done < "$BD/rtl.files"
echo "== copied $i RTL files"

# ---------------------------------------------------------------- (b) real vendor IP providers
for ip in riscv_ae350_soc eits_ddr3_hynix_400m eits_dvi_tx_720p60 eits_tmds_pll1 \
          eits_camera_line_sdp eits_ae350_pll_800_50_50 eits_neural_pll gowin_pll_400M \
          eits_vfb_rgb565_triple_720p pll_init timescale i2c_master_defines \
          eits_ae350_pll_800_50_50_mod eits_neural_pll_mod eits_tmds_pll1_mod gowin_pll_400M_mod; do
    f=$SRC/build_src/$ip.v
    [ -f "$f" ] || { echo "run_build_p10: missing IP provider $f" >&2; exit 3; }
    [ ! -e "$BD/src/$ip.v" ] || { echo "run_build_p10: duplicate IP basename $ip.v" >&2; exit 3; }
    cp "$f" "$BD/src/" || exit 3
done
echo "== copied vendor-IP provider and include files"

# ---------------------------------------------------------------- constraints
cp "$SRC/constraints/eits_soc_p10.cst" "$BD/src/" || exit 3
cp "$SRC/constraints/eits_soc_p10.sdc" "$BD/src/" || exit 3
echo "== constraints: eits_soc_p10.cst/.sdc"
cp "$FPGA/build_p10_soc.tcl" "$BD/" || exit 3
cp "$FPGA/run_build_p10.sh" "$BD/" || exit 3
cp "$FPGA/Verification/analysis/check_p10_route.py" "$BD/" || exit 3
cp "$FPGA/Verification/soc_flow/p10_clock_contract.py" "$BD/" || exit 3
cp "$FPGA/Verification/analysis/run_gowin_locked.py" "$BD/" || exit 3
(cd "$BD" && shasum -a 256 src/* build_p10_soc.tcl run_build_p10.sh check_p10_route.py p10_clock_contract.py run_gowin_locked.py > inputs.sha256) || exit 3
if [ "$KEEP" = 1 ]; then
    cp "$BD/inputs.sha256" "$BD/closure.list" "$BD/rtl.files" "$BD/build_p10_soc.tcl" \
        "$BD/run_build_p10.sh" "$BD/check_p10_route.py" "$BD/p10_clock_contract.py" \
        "$BD/run_gowin_locked.py" "$OUT/" || exit 3
fi
if [ "$STAGE" = prepare ]; then
    echo "BUILD_P10: PREPARED dir=$BD"
    exit 0
fi

# ---------------------------------------------------------------- run
export DYLD_LIBRARY_PATH="$GOWIN/lib"
export DYLD_FRAMEWORK_PATH="$GOWIN/lib"
export QT_QPA_PLATFORM=offscreen
cd "$BD" || exit 2
set -- "$GOWIN/bin/gw_sh" "$BD/build_p10_soc.tcl" "$BD" eits_soc_top_p10 50 "$STAGE"
shasum -a 256 "$1" > "$BD/gowin.sha256" || exit 3
if [ -n "${GOWIN_TIMEOUT:-}" ]; then
    command -v timeout >/dev/null || { echo "BLOCKED: GNU timeout not found" >&2; exit 4; }
    set -- timeout -k 15s "$GOWIN_TIMEOUT" "$@"
fi
printf '%s\n' "$@" > "$BD/gowin.argv"
python3 -B "$BD/run_gowin_locked.py" "$@" \
    > "$BD/gw_sh.log" 2>&1
RC=$?
echo "== gw_sh rc=$RC  (log $BD/gw_sh.log)"
tail -5 "$BD/gw_sh.log" | sed 's/^/   /'

# ---------------------------------------------------------------- reports
PNR=$BD/proj/eits_soc_top_p10_p10/impl/pnr
STA_RC=0
if [ "$STAGE" = all ]; then
    python3 -B "$BD/check_p10_route.py" "$BD/gw_sh.log" "$PNR/eits_soc_top_p10.tr" \
        "$PNR/eits_soc_top_p10.fs" --stage "$BD" > "$BD/route_sta.txt" || STA_RC=$?
    cat "$BD/route_sta.txt"
    if [ -f "$PNR/eits_soc_top_p10.fs" ]; then
        shasum -a 256 "$PNR/eits_soc_top_p10.fs" > "$BD/bitstream.sha256" || exit 3
    fi
fi
if [ "$KEEP" = 1 ]; then
    cp "$BD/gw_sh.log" "$BD/gowin.argv" "$BD/gowin.sha256" "$OUT/" || exit 3
    if [ "$STAGE" = all ]; then
        cp "$BD/route_sta.txt" "$OUT/" || exit 3
        if [ -f "$BD/bitstream.sha256" ]; then cp "$BD/bitstream.sha256" "$OUT/" || exit 3; fi
    fi
    find "$BD/proj" -type f \( -name '*.rpt' -o -name '*.tr' -o -name '*.log' -o \
        -name '*.html' -o -name '*.txt' -o -name '*.json' -o -name '*.timing_paths' \) -print |
    while IFS= read -r f; do
        rel=${f#"$BD/proj/"}
        mkdir -p "$OUT/$(dirname "$rel")" && cp "$f" "$OUT/$rel" || exit 3
    done || exit 3
    (cd "$OUT" && find . -type f ! -name SHA256SUMS.txt -exec shasum -a 256 {} + > SHA256SUMS.txt) || exit 3
    echo "== reports copied to impl_p10/$STAMP"
fi

if [ "$RC" != 0 ]; then
    echo "BUILD_P10: FAIL gw_sh rc=$RC  dir=$BD"
    exit "$RC"
fi
if [ "$STAGE" = all ]; then
    [ "$STA_RC" = 0 ] || exit "$STA_RC"
    [ -f "$PNR/eits_soc_top_p10.fs" ] && [ -s "$PNR/eits_soc_top_p10.fs" ] || {
        echo "BUILD_P10: missing or empty $PNR/eits_soc_top_p10.fs" >&2; exit 1; }
    echo "BUILD_P10: PASS D1 route/STA (bitstream $PNR/eits_soc_top_p10.fs)"
else
    echo "BUILD_P10: SYNTH-ONLY rc=0 dir=$BD"
fi
exit 0
