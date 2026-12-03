#!/bin/zsh
# Runner of the P10 DDR hub glue testbenches (lane HB / WP-GLUE a):
#   eits_p10_ddr_hub, eits_p10_ahb64_bridge_rc, eits_p10_ddr_h_guard, eits_p10_rst_rep
#
# usage: run_hub_tbs.sh <hub|rc|guard|rst|all> [OUTDIR]
#   builds and runs with Icarus Verilog (iverilog -g2012 / vvp); nothing is written inside the package.
#   The DDR model is Verification/soc_sim/models/ddr3_native_model.v (included by path, never copied, never modified); the lane-D
#   files (arbiter, queues, bridge, subsystem, DMA) are included by path from src/rtl_p10, or from $LANED when that directory holds a
#   file of the same name (used to run the regression on the memory-style patched copies of lane MM without touching the package).
#   OUTDIR defaults to /tmp/eits_p10_hub_tbs.  Targets and verdict lines:
#     rst     TB_P10_RSTREP   reset replica tree (async assert, sync release, replica count, V2 recipe)
#     guard   TB_P10_GUARD    window guard with pipelined AHB (unit slave + real hub / arbiter / model), 3 seeds
#     rc      TB_P10_AHBRC    read-combining bridge + arbiter + model; 6 clock ratio / phase variants + 2 more seeds
#     hub     TB_P10_HUB      hub vs model, raw clients 2/3, CPU window, differential vs eits_p10_ddr_subsys, reset; 2 seeds
#   Every run prints its verdict line; the LAST line of the output is the aggregate verdict of the target:
#     TB_P10_<TARGET>: PASS checks=N errors=0 runs=R   |   TB_P10_<TARGET>: FAIL ...
#   Exit status 0 only if every run printed PASS and returned 0.  At most two simulations run at a time (JOBS=<n> changes it).
set -u
HERE=${0:A:h}
SRC=${HERE:h}
PKG=${SRC:h:h}
MODELS=$PKG/Verification/soc_sim/models
TARGET=${1:-all}
OUT=${2:-/tmp/eits_p10_hub_tbs}
mkdir -p "$OUT" || exit 2
JOBS=${JOBS:-2}
LANED=${LANED:-}
rc_all=0
: > "$OUT/summary.txt"

# path of a lane-D file: $LANED copy if present, else the package file
ld() { if [[ -n "$LANED" && -f "$LANED/$1" ]]; then echo "$LANED/$1"; else echo "$SRC/$1"; fi; }

ARB=( "$(ld eits_p10_ddr_arb.v)" "$(ld eits_p10_ddr_ctx.v)" "$(ld eits_p10_ddr_dataq.v)" "$(ld eits_p10_ddr_wstage.v)" "$(ld eits_p10_fifo.v)" )
HUBF=( "$SRC/eits_p10_ddr_hub.v" "$SRC/eits_p10_ahb64_bridge_rc.v" "$SRC/eits_p10_cdc_sync.v" "${ARB[@]}" )
SUBF=( "$(ld eits_p10_ddr_subsys.v)" "$(ld eits_p10_dma.v)" "$(ld eits_p10_ahb64_bridge.v)" )

# build <name> <top> <files...>  ->  $OUT/<name>.vvp
build() {
  local name=$1 top=$2; shift 2
  iverilog -g2012 -Wall -Wno-timescale -s "$top" -o "$OUT/$name.vvp" "$@" > "$OUT/$name.compile.log" 2>&1
  local rc=$?
  if [[ $rc -ne 0 ]]; then
    echo "$name: COMPILE_FAIL rc=$rc (log $OUT/$name.compile.log)" | tee -a "$OUT/summary.txt"
    rc_all=1; return 1
  fi
  return 0
}

typeset -a TAGS VVPS ARGS
TAGS=(); VVPS=(); ARGS=()
queue() { TAGS+=("$1"); VVPS+=("$2"); ARGS+=("$3"); }          # tag, vvp name, plusargs (one string)

run_one() {                                                    # index into the queue
  local i=$1 tag=${TAGS[$1]} vvp=${VVPS[$1]} line rc ok
  rm -f "$OUT/$tag.verdict" "$OUT/$tag.ok"
  ( cd "$OUT" && vvp -n "$OUT/$vvp.vvp" ${=ARGS[$i]} ) > "$OUT/$tag.run.log" 2>&1
  rc=$?
  line=$(grep -E "TB_P10_[A-Z0-9]+: (PASS|FAIL)" "$OUT/$tag.run.log" | tail -1)
  if [[ "$line" == *PASS* && $rc -eq 0 ]]; then ok=1; else ok=0; fi
  echo "$tag: rc=$rc ${line:-NO_VERDICT}" > "$OUT/$tag.verdict"
  echo $ok > "$OUT/$tag.ok"
}

# execute the queue, at most JOBS simulations at a time, then print the verdicts and the aggregate line <VERDICT_NAME>
execute() {
  local vname=$1 i j n=${#TAGS} sum=0 runs=0 bad=0 c
  i=1
  while (( i <= n )); do
    j=0
    while (( j < JOBS && i <= n )); do run_one $i & ; (( i++ )); (( j++ )); done
    wait
  done
  for (( i = 1; i <= n; i++ )); do
    cat "$OUT/${TAGS[$i]}.verdict" | tee -a "$OUT/summary.txt"
    (( runs++ ))
    if [[ "$(cat $OUT/${TAGS[$i]}.ok 2>/dev/null)" == 1 ]]; then
      c=$(sed -n 's/.*checks=\([0-9]*\).*/\1/p' "$OUT/${TAGS[$i]}.verdict" | tail -1)
      (( sum += ${c:-0} ))
    else
      bad=1; rc_all=1
    fi
  done
  TAGS=(); VVPS=(); ARGS=()
  AGG_LINE="$vname: $([[ $bad == 0 ]] && echo PASS || echo FAIL) checks=$sum errors=$([[ $bad == 0 ]] && echo 0 || echo '>0') runs=$runs"
}

do_rst() {
  build rst tb_eits_p10_rst_rep "$SRC/tb/tb_eits_p10_rst_rep.v" "$SRC/eits_p10_rst_rep.v" || { AGG_LINE="TB_P10_RSTREP: FAIL compile"; return; }
  queue rst rst ""
  execute TB_P10_RSTREP
}
do_guard() {
  build guard tb_eits_p10_ddr_h_guard "$SRC/tb/tb_eits_p10_ddr_h_guard.v" "$SRC/eits_p10_ddr_h_guard.v" "${HUBF[@]}" "$MODELS/ddr3_native_model.v" \
    || { AGG_LINE="TB_P10_GUARD: FAIL compile"; return; }
  local sx
  for sx in 0 1 2; do queue "guard_seedx$sx" guard "+SEEDX=$sx"; done
  execute TB_P10_GUARD
}
do_rc() {
  build rc tb_eits_p10_ahb64_rc "$SRC/tb/tb_eits_p10_ahb64_rc.v" "$SRC/eits_p10_ahb64_bridge_rc.v" "$SRC/eits_p10_cdc_sync.v" "${ARB[@]}" "$MODELS/ddr3_native_model.v" \
    || { AGG_LINE="TB_P10_AHBRC: FAIL compile"; return; }
  local v
  # hclk period, dclk period, hclk phase (ns): 50 / 100 MHz with several phases, a skewed one, unrelated ratios
  for v in "20.0 10.0 0.0" "20.0 10.0 3.3" "20.0 10.0 7.9" "21.7 9.3 0.0" "20.0 13.7 4.1" "18.3 10.0 2.0"; do
    set -- ${=v}
    queue "rc_hp$1_dp$2_ph$3" rc "+HP=$1 +DP=$2 +PH=$3"
  done
  queue "rc_seedx5" rc "+HP=20.0 +DP=10.0 +PH=1.7 +SEEDX=5"
  queue "rc_seedx9" rc "+HP=21.7 +DP=9.3 +PH=6.1 +SEEDX=9"
  execute TB_P10_AHBRC
}
do_hub() {
  build hub tb_eits_p10_ddr_hub "$SRC/tb/tb_eits_p10_ddr_hub.v" "${HUBF[@]}" "${SUBF[@]}" "$MODELS/ddr3_native_model.v" \
    || { AGG_LINE="TB_P10_HUB: FAIL compile"; return; }
  queue "hub_seedx0" hub ""
  queue "hub_seedx7" hub "+SEEDX=7"
  execute TB_P10_HUB
}

AGG_LINE=""
case $TARGET in
  rst)   do_rst ;;
  guard) do_guard ;;
  rc)    do_rc ;;
  hub)   do_hub ;;
  all)   do_rst; echo "$AGG_LINE"; do_guard; echo "$AGG_LINE"; do_rc; echo "$AGG_LINE"; do_hub
         [[ $rc_all == 0 ]] && AGG_LINE="TB_P10_HUBGLUE: PASS (rst, guard, rc, hub; out=$OUT)" || AGG_LINE="TB_P10_HUBGLUE: FAIL (see $OUT/summary.txt)" ;;
  *) echo "usage: $0 <hub|rc|guard|rst|all> [OUTDIR]"; exit 2 ;;
esac
echo "$AGG_LINE" | tee -a "$OUT/summary.txt"
exit $rc_all
