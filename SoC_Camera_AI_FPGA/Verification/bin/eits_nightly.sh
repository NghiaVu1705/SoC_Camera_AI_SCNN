#!/bin/zsh
# VR-02: Non-daemon Nightly/CI Regression Runner for EyeInTheSky SoC Camera AI (P10).
# Usage: eits_nightly.sh [--out <DIR>] [--full] [--quick-cov] [--reuse-cov <COV_DAT>]
# Exit 0 only when all gates PASS. No persistent background daemons are started.
set -u
export PYTHONDONTWRITEBYTECODE=1
SELF=${0:A}
BIN=${SELF:h}
VER=${BIN:h}
PKG=${VER:h}
STAMP=$(date +%Y%m%d_%H%M%S)
OUT=""
FULL=0
QUICK_COV=1
REUSE_DAT=""
while (( $# )); do
  case $1 in
    --out) OUT=$2; shift 2 ;;
    --full) FULL=1; QUICK_COV=0; shift ;;
    --quick-cov) QUICK_COV=1; shift ;;
    --reuse-cov) REUSE_DAT=$2; shift 2 ;;
    *) OUT=$1; shift ;;
  esac
done
OUT=${OUT:-/tmp/eits_nightly_$STAMP}
mkdir -p "$OUT"/{logs,results} || exit 2

ROOT_PKG=${PKG:h}
PKG_LINK=$PKG
ROOT_LINK=$ROOT_PKG
ALIAS=""
if [[ "$ROOT_PKG" == *" "* ]]; then
  ALIAS=/tmp/eits_nightly_root_$$
  ln -s "$ROOT_PKG" "$ALIAS"
  ROOT_LINK=$ALIAS
  PKG_LINK="$ALIAS/${PKG:t}"
  trap 'rm -f "$ALIAS"' EXIT
fi

V_L="$PKG_LINK/Verification"
rc_all=0
rows=()

run_step() {
  local name=$1; shift
  local log="$OUT/logs/${name}.log"
  local t0=$SECONDS
  "$@" > "$log" 2>&1
  local rc=$?
  local dt=$((SECONDS - t0))
  local verdict=$(grep -E '(PASS|FAIL|OK|BLOCKED)' "$log" | tail -n 1 | tr -d '\r')
  rows+=("| \`$name\` | $([[ $rc -eq 0 ]] && echo PASS || echo FAIL) | ${dt}s | ${verdict:-rc=$rc} |")
  echo "[$name] rc=$rc (${dt}s) ${verdict:-}"
  [[ $rc -eq 0 ]] || rc_all=1
}

run_step pins          python3 -B "$V_L/analysis/check_pins.py" "$PKG_LINK/src/rtl_canonical" "$V_L/pins"
run_step p10cov        python3 -B "$V_L/analysis/p10_module_coverage.py" "$PKG_LINK"
run_step icd           python3 -B "$V_L/analysis/check_icd.py" --root "$ROOT_LINK"
run_step mem_style     python3 -B "$V_L/analysis/mem_style_lint.py"
run_step p10_lint      zsh "$V_L/p10/run_p10_lint.sh" "$OUT/p10_lint"
zsh "$V_L/soc_sim/run_p10_top_elab.sh" --list p10c | awk '$1=="R"{print $2}' > "$OUT/top_rst_p10c.f" || true
run_step top_rst_lint  python3 -B "$V_L/analysis/rst_fanout_lint.py" --top eits_soc_top_p10 --filelist "$OUT/top_rst_p10c.f" --src "$PKG_LINK/src" --workdir "$OUT/top_rst" --json "$OUT/logs/top_rst.json" -D EITS_SEQ_MIN
run_step top_cdc_lint  python3 -B "$V_L/analysis/cdc_lint_p10.py" --config "$V_L/analysis/cdc_soc_top_waivers.json" --json "$OUT/logs/top_cdc.json"
run_step formal        zsh "$V_L/formal/run_formal_p10.sh" "$OUT/formal"
run_step traffic       zsh "$V_L/p10/run_p10_tb.sh" traffic "$OUT/p10_traffic"
run_step mean6         zsh "$V_L/p10/run_p10_tb.sh" mean6 "$OUT/p10_mean6"
run_step eng_smoke     zsh "$PKG_LINK/src/rtl_p10/tools/run_engine_smoke.sh" "$OUT/eng_smoke" --only smoke
run_step eng_chain     zsh "$PKG_LINK/src/rtl_p10/tools/run_engine_smoke.sh" "$OUT/eng_chain" --only chain
run_step eng_faults    zsh "$PKG_LINK/src/rtl_p10/tools/run_engine_smoke.sh" "$OUT/eng_faults" --only faults
run_step soc_top       zsh "$V_L/soc_sim/run_p10_soc_top.sh" "$OUT/soc_top"
run_step rdc_reset     zsh "$V_L/soc_sim/run_p10_rdc_reset.sh" "$OUT/rdc_reset"
run_step fw_trace      zsh "$V_L/soc_sim/run_p10_fw_trace.sh" "$OUT/fw_trace"

if [[ -n "$REUSE_DAT" && -f "$REUSE_DAT" ]]; then
  run_step coverage python3 -B "$V_L/analysis/coverage_report.py" --dat "$REUSE_DAT" --waivers "$V_L/coverage/p10_cov_waivers.json" --md "$OUT/logs/cov_report.md" --json "$OUT/logs/cov_report.json"
else
  cflag=""
  (( QUICK_COV )) && cflag="--quick"
  run_step coverage zsh "$V_L/coverage/run_verilator_coverage.sh" "$OUT/coverage" ${cflag:+$cflag}
fi

{
  echo "# EyeInTheSky P10 Nightly Regression Summary ($STAMP)"
  echo ""
  echo "- **Overall Status**: $([[ $rc_all -eq 0 ]] && echo '**PASS**' || echo '**FAIL**')"
  echo "- **Workspace**: \`$PKG\`"
  echo "- **Scratch Outdir**: \`$OUT\`"
  echo ""
  echo "| Gate | Status | Duration | Verdict |"
  echo "|---|---|---:|---|"
  for r in "${rows[@]}"; do echo "$r"; done
} > "$OUT/nightly_summary.md"

cat "$OUT/nightly_summary.md"
echo "NIGHTLY_CI: $([[ $rc_all -eq 0 ]] && echo PASS || echo FAIL) out=$OUT"
exit $rc_all
