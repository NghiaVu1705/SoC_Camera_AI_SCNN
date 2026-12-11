#!/bin/zsh
# Graph oracle VN-10: unit tests, bundle cross-check, golden self-check, negative controls.
#
# usage: run_graph_ref.sh [--no-bundle] <OUTDIR>
#   env: EITS_GOLDEN    golden directory (default: the hw_handoff_v1/golden path of golden_io.py)
#        EITS_FPGA_ROOT package root (default: the SoC_Camera_AI_FPGA directory of this script)
#
# Steps (everything is written below <OUTDIR>, never into the package):
#   1  bundle    gen_p10_program.py + gen_p10_records.py --commands-hex regenerate program.map.json and
#                hex/cmds_index.hex (3939 commands) into <OUTDIR>/bundle        (skipped by --no-bundle)
#   2  all       graph_ref.py all [--bundle <OUTDIR>/bundle]:
#                selftest        kernels vs scalar references, conv vs naive loops, tile grid / slicing,
#                                70 conv nodes regenerated tile by tile, packers, golden-like write_case
#                xcheck-bundle   descriptors, ADD words, weight rows, model table and every (node, group,
#                                tile) command of the generated bundle vs the oracle's own view
#                check           every node / accumulator / LIF state of the 9 golden cases (chained, isolated,
#                                tile-wise, warm chain, packed view, coverage statistics, SHA-checked golden)
#                negative        16 controls: one weight / bias / shift / ADD leg / threshold / input sample /
#                                state cell / expected value / golden byte / package byte / tile / kernel rule
#                                corrupted, the first mismatch must be reported at the right place
# Log: <OUTDIR>/graph_ref.log (the whole output).  Last line:
#   'GRAPH_REF: PASS nodes=N cases=M errors=0'   rc 0
#   'GRAPH_REF: FAIL nodes=N cases=M errors=E'   rc 1
#   'GRAPH_REF: BLOCKED'                         rc 3 (numpy or the golden directory is missing)
set -u
setopt pipefail
export PYTHONDONTWRITEBYTECODE=1
HERE=${0:a:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
USE_BUNDLE=1
if [[ ${1:-} == --no-bundle ]]; then USE_BUNDLE=0; shift; fi
(( $# == 1 )) || { sed -n '2,24p' "$0"; exit 2; }
OUT=${1:a}

# never write into the package (compare physical paths: the package may be reached through an alias)
PKG=${ROOT:A:h}
if [[ ${OUT:A} == "$PKG" || ${OUT:A} == "$PKG"/* ]]; then
  echo "GRAPH_REF: refusing to write inside the package: $OUT" >&2
  exit 2
fi
(( $+commands[python3] )) || { echo "BLOCKED: python3 not found"; echo "GRAPH_REF: BLOCKED"; exit 3; }
python3 -B -c 'import numpy' 2>/dev/null || { echo "BLOCKED: numpy"; echo "GRAPH_REF: BLOCKED"; exit 3; }
[[ -r $HERE/graph_ref.py ]] || { echo "GRAPH_REF: FAIL: $HERE/graph_ref.py not found" >&2; exit 2; }
mkdir -p "$OUT" || exit 2
LOG=$OUT/graph_ref.log
: > "$LOG"
say() { print -r -- "$*" | tee -a "$LOG"; }

say "graph oracle VN-10: package $ROOT, out $OUT"
say "python3 $(python3 -B -c 'import sys,numpy; print(sys.version.split()[0], "numpy", numpy.__version__)')"
BUNDLE_ARGS=()
if (( USE_BUNDLE )); then
  B=$OUT/bundle
  rm -rf "$B"; mkdir -p "$B/hex" "$B/logs" || exit 2
  GEN_PROGRAM=$ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py
  GEN_RECORDS=$ROOT/src/rtl_p10/tools/gen_p10_records.py
  for f in $GEN_PROGRAM $GEN_RECORDS; do
    [[ -r $f ]] || { say "GRAPH_REF: FAIL: generator $f not found"; say "GRAPH_REF: FAIL nodes=0 cases=0 errors=1"; exit 1; }
  done
  say "step 1: regenerate program.map.json and hex/cmds_index.hex into $B"
  python3 -B "$GEN_PROGRAM" --repo-root "$ROOT" --out "$B/program.bundle" --map "$B/program.map.json" \
      --hex-dir "$B/hex" > "$B/logs/01_program.log" 2>&1
  rc=$?
  if (( rc != 0 )); then
    tail -5 "$B/logs/01_program.log" | tee -a "$LOG"
    say "GRAPH_REF: FAIL nodes=0 cases=0 errors=1 (gen_p10_program.py rc=$rc, log $B/logs/01_program.log)"; exit 1
  fi
  python3 -B "$GEN_RECORDS" --repo-root "$ROOT" --program-bundle "$B/program.bundle" --out "$B/records.bundle" \
      --map "$B/records.map.json" --hex-dir "$B/hex" --commands-hex "$B/hex" > "$B/logs/02_records.log" 2>&1
  rc=$?
  if (( rc != 0 )); then
    tail -5 "$B/logs/02_records.log" | tee -a "$LOG"
    say "GRAPH_REF: FAIL nodes=0 cases=0 errors=1 (gen_p10_records.py rc=$rc, log $B/logs/02_records.log)"; exit 1
  fi
  say "  $(grep -h 'wrote' "$B/logs/02_records.log" | tail -1)"
  BUNDLE_ARGS=(--bundle "$B")
fi

say "step 2: graph_ref.py all ${BUNDLE_ARGS[*]}"
export EITS_FPGA_ROOT=$ROOT
python3 -B "$HERE/graph_ref.py" all "${BUNDLE_ARGS[@]}" 2>&1 | tee -a "$LOG"
rc=${pipestatus[1]}
# the verdict line printed by graph_ref.py is the last line of the output and of the log
exit $rc
