#!/bin/bash
set -uo pipefail
TIER="${1:?usage: run_tier.sh <tier> <stage1> [stage2 ...]}"
shift
STAGES=("$@")

SAFE="/tmp/SoC_Camera_AI_ASIC"
OPENROAD_HOME="${HOME}/Documents/OpenROAD"
ORFS_DIR="${OPENROAD_HOME}/ORFS_Source"
FLOW_DIR="${ORFS_DIR}/flow"
BREW="/opt/homebrew"

export PATH="${BREW}/opt/coreutils/libexec/gnubin:${BREW}/opt/gnu-sed/libexec/gnubin:/Applications/klayout.app/Contents/MacOS:${ORFS_DIR}/tools/install/OpenROAD/bin:${ORFS_DIR}/tools/install/yosys/bin:${BREW}/bin:${PATH}"
export KLAYOUT_CMD="/Applications/klayout.app/Contents/MacOS/klayout"

CFG="${SAFE}/designs_d1_21e/${TIER}/config.mk"
REP="${SAFE}/Report-OpenROAD-d1_21e/${TIER}"
CSV="${REP}/stage_metrics.csv"
LOGDIR="${REP}/logs"
mkdir -p "${LOGDIR}"

for ST in "${STAGES[@]}"; do
  "${SAFE}/scripts/stage_run.sh" "${TIER}" "${ST}" "${LOGDIR}" "${CSV}" -- \
    make -C "${FLOW_DIR}" DESIGN_CONFIG="${CFG}" FLOW_VARIANT=d1_21e EQUIVALENCE_CHECK=0 LEC_CHECK=0 "${ST}"
  RC=$?
  if [ $RC -ne 0 ]; then
    echo "[STOP] ${TIER} stage ${ST} failed rc=${RC}" >&2
    exit $RC
  fi
done
echo "[DONE] ${TIER}: ${STAGES[*]} ALL PASS"
