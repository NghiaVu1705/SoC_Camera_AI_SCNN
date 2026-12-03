#!/bin/zsh
# P10 static-analysis gate (contract S8.1(b), S2.3, S2.6, S3.1 item 4: MR-1..MR-6, R-RST-1..3, decisions D-24 / D-30 / D-31).
#
# usage: run_p10_lint.sh <OUTDIR>                  full gate: self-test + the three tools on the live tree
#        run_p10_lint.sh <OUTDIR> --selftest-only  only the self-test (seeded mutants must be caught, clean fixtures must pass)
#        run_p10_lint.sh <OUTDIR> --quick          full gate without the slow Yosys unit (engine top: minutes on a loaded machine)
#
# What runs (all build products and logs go to <OUTDIR>, never into the package; python3 -B everywhere):
#   1  Verification/analysis/p10_lint_selftest.py   fixtures + textual mutants of the real RTL: every mutant CAUGHT, every clean case PASS
#   2  Verification/analysis/mem_style_lint.py      inventory of EVERY array of the P10-owned RTL (MR-a..MR-e) + instance tables
#   3  Verification/analysis/cdc_lint_p10.py        structural CDC rules of S2.6 on every unit of its LIVE_UNITS table
#   4  Verification/analysis/rst_fanout_lint.py     reset-net fan-out per clock domain, replica list of S2.3 (Yosys flatten, one run per unit)
# Steps 2-4 judge the live tree: until WP-MEM / WP-GLUE are complete they FAIL on purpose (distributed_ram, unannotated arrays,
# unattributed synchronisers); the findings are the deliverable.  Step 1 does not depend on the state of the tree.
# Last line = verdict.  Exit 0 PASS, 1 FAIL, 2 build problem, 4 BLOCKED (tool missing).
set -u
HERE=${0:A:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
SRC="$ROOT/src"
AN="$ROOT/Verification/analysis"
MODE=full
OUTARG=""
for a in "$@"; do
  case $a in
    --selftest-only) MODE=selftest ;;
    --quick) MODE=quick ;;
    -*) print -u2 "usage: $0 <OUTDIR> [--selftest-only|--quick]"; exit 64 ;;
    *) OUTARG=$a ;;
  esac
done
[[ -n $OUTARG ]] || { print -u2 "usage: $0 <OUTDIR> [--selftest-only|--quick]"; exit 64; }
mkdir -p "$OUTARG" || { echo "P10_LINT: FAIL cannot create $OUTARG"; exit 2; }
OUT=${OUTARG:A}
PKG=${ROOT:h:A}
case "$OUT" in "$PKG"|"$PKG"/*) echo "P10_LINT: FAIL refusing to write inside the package: $OUT"; exit 2 ;; esac
(( $+commands[python3] )) || { echo "P10_LINT: BLOCKED python3 not found in PATH"; exit 4; }
for f in mem_style_lint.py cdc_lint_p10.py rst_fanout_lint.py p10_lint_selftest.py; do
  [[ -r $AN/$f ]] || { echo "P10_LINT: FAIL missing $AN/$f"; exit 2; }
done
PY=(python3 -B)
rm -f "$OUT"/rc_*.txt(N)

verdict_of() {   # <log> <PREFIX> -> the last line that starts with PREFIX
  grep -E "^$2" "$1" | tail -1
}

# ----------------------------------------------------------------------------------------------- 1 self-test
rc_self=99
echo "== p10_lint[1/4] self-test (fixtures, seeded mutants, mutants of the real RTL)"
"${PY[@]}" "$AN/p10_lint_selftest.py" --outdir "$OUT/selftest" > "$OUT/selftest.log" 2>&1; rc_self=$?
grep -E "^(MISSED|FALSE-POSITIVE|ERROR|SKIP)" "$OUT/selftest.log" | head -20
echo "$(verdict_of "$OUT/selftest.log" P10_LINT_SELFTEST:)   [rc=$rc_self, log $OUT/selftest.log]"

if [[ $MODE == selftest ]]; then
  if (( rc_self == 0 )); then echo "P10_LINT: PASS (self-test only: $(verdict_of "$OUT/selftest.log" P10_LINT_SELFTEST: | sed 's/^P10_LINT_SELFTEST: PASS //'))"; exit 0; fi
  echo "P10_LINT: FAIL (self-test rc=$rc_self, log $OUT/selftest.log)"; exit 1
fi

# ----------------------------------------------------------------------------------------------- 4 reset fan-out (background, slowest)
rc_rst=99
RSTQ=()
[[ $MODE == quick ]] && RSTQ=(--quick)
if (( $+commands[yosys] )); then
  ( "${PY[@]}" "$AN/rst_fanout_lint.py" --live "${RSTQ[@]}" --src "$SRC" --workdir "$OUT/rst" --json "$OUT/rst.json" > "$OUT/rst_fanout_lint.log" 2>&1; echo $? > "$OUT/rc_rst.txt" ) &
  RST_PID=$!
else
  echo "p10_lint[4/4]: BLOCKED yosys not found in PATH (rst_fanout_lint needs it)"
  echo 4 > "$OUT/rc_rst.txt"; RST_PID=""
fi

# ----------------------------------------------------------------------------------------------- 2 memory style
echo "== p10_lint[2/4] mem_style_lint (every array of the P10-owned RTL; instance tables of the tops below)"
tops=()
for t in eits_p10_ddr_hub eits_p10_eng_xing eits_p10_ddr_subsys eits_p10_preprocess eits_engine_top_full eits_soc_top_p10; do
  grep -qsE "^module[[:space:]]+$t\b" "$SRC"/rtl_p10/*.v "$SRC"/rtl_soc/*.v && tops+=($t)
done
LIBS=("$SRC"/rtl_soc/vid/*.v(N) "$SRC"/rtl_soc/cam/*.v(N) "$SRC"/rtl_soc/eits_*.v(N) "$SRC"/rtl_canonical/*.v(N))
TOPARGS=()
(( ${#tops} )) && TOPARGS=(--top $tops --lib $LIBS)
"${PY[@]}" "$AN/mem_style_lint.py" --src "$SRC" "${TOPARGS[@]}" --json "$OUT/mem.json" > "$OUT/mem_style_lint.log" 2>&1; rc_mem=$?
sed -n '/== per-file counts ==/,/^$/p' "$OUT/mem_style_lint.log"
sed -n '/== findings per rule ==/,/^$/p' "$OUT/mem_style_lint.log"
echo "$(verdict_of "$OUT/mem_style_lint.log" MEM_STYLE_LINT:)   [rc=$rc_mem, log $OUT/mem_style_lint.log]"

# ----------------------------------------------------------------------------------------------- 3 CDC
echo "== p10_lint[3/4] cdc_lint_p10 (structural rules of S2.6, one unit per crossing module)"
"${PY[@]}" "$AN/cdc_lint_p10.py" --live --src "$SRC" --json "$OUT/cdc.json" > "$OUT/cdc_lint_p10.log" 2>&1; rc_cdc=$?
grep -E "^(===|CDC unit)|FAIL |WARN " "$OUT/cdc_lint_p10.log" | grep -v "^CDC_LINT_P10:" | cut -c1-260
echo "$(verdict_of "$OUT/cdc_lint_p10.log" CDC_LINT_P10:)   [rc=$rc_cdc, log $OUT/cdc_lint_p10.log]"

# ----------------------------------------------------------------------------------------------- 4 wait for the reset fan-out
echo "== p10_lint[4/4] rst_fanout_lint (reset fan-out per clock domain, replica list of S2.3)"
[[ -n ${RST_PID:-} ]] && wait $RST_PID
rc_rst=$(cat "$OUT/rc_rst.txt" 2>/dev/null || echo 99)
if [[ -r $OUT/rst_fanout_lint.log ]]; then
  grep -E "^(=== unit|RST unit)|FAIL" "$OUT/rst_fanout_lint.log" | grep -v "^RST_FANOUT_LINT:" | cut -c1-240
  echo "$(verdict_of "$OUT/rst_fanout_lint.log" RST_FANOUT_LINT:)   [rc=$rc_rst, log $OUT/rst_fanout_lint.log]"
fi

# ----------------------------------------------------------------------------------------------- verdict
v() { [[ $1 == 0 ]] && echo PASS || echo "FAIL(rc=$1)"; }
summary="selftest=$(v $rc_self) mem=$(v $rc_mem) cdc=$(v $rc_cdc) rst=$(v $rc_rst)"
if [[ $rc_rst == 4 ]]; then echo "P10_LINT: BLOCKED $summary (yosys missing)"; exit 4; fi
if (( rc_self == 0 && rc_mem == 0 && rc_cdc == 0 && rc_rst == 0 )); then echo "P10_LINT: PASS $summary (logs in $OUT)"; exit 0; fi
echo "P10_LINT: FAIL $summary (logs in $OUT)"
exit 1
