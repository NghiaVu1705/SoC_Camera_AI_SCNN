#!/bin/zsh
# p10_wl_mutants.sh - mutation test of the independent weight-loader testbench (block WL).
# Every mutant is one planted bug (`ifdef MUT_<name>) in the contract-derived reference implementation
# Verification/engine/p10_wl_ref_dut.v; the testbench tb_p10_weight_loader.v must FAIL on each of them
# (a surviving mutant = a hole in the testbench).  The unmutated reference must PASS (control run).
#
# usage: p10_wl_mutants.sh <OUTDIR outside the package> [--jobs N] [--full] [name ...]
#   --jobs N   simulations run concurrently (default 2)
#   --full     run the testbench without +QUICK (default: +QUICK, +STOPFAIL)
#   name ...   only these mutants (default: all)
# Needs the vectors of p10_wl_ref.py in <OUTDIR>/vec (run_weight_loader_tb.sh creates them; this script
# creates them itself when they are missing).
# stdout: one line per mutant 'MUT <name>: KILLED|SURVIVED ...', last line 'WL-MUTANTS: killed=K survived=S total=T'.
# exit status 0 when every mutant was killed and the control passed, 1 otherwise, 2 usage, 3 tool missing.
set -u
HERE=${0:a:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PRIM=${PRIM:-$GOWIN/simlib/gw5a/prim_sim.v}
JOBS=2
QUICKARG=(+QUICK +STOPFAIL)
NAMES=()
OUT=""
while (( $# )); do
  case $1 in
    --jobs) JOBS=$2; shift 2;;
    --full) QUICKARG=(+STOPFAIL); shift;;
    -*) print -u2 "usage: $0 <OUTDIR> [--jobs N] [--full] [name ...]"; exit 2;;
    *) if [[ -z $OUT ]]; then OUT=$1; else NAMES+=($1); fi; shift;;
  esac
done
[[ -n $OUT ]] || { print -u2 "usage: $0 <OUTDIR> [--jobs N] [--full] [name ...]"; exit 2; }
case ${OUT:A} in ${ROOT:A}/*) print -u2 "OUTDIR must be outside the package"; exit 2;; esac
for t in iverilog vvp python3; do (( $+commands[$t] )) || { echo "BLOCKED: $t not found"; exit 3; }; done
[[ -r $PRIM ]] || { echo "BLOCKED: vendor model $PRIM missing"; exit 3; }
mkdir -p "$OUT/mut"
if [[ ! -r $OUT/vec/wli_meta.hex ]]; then
  python3 -B "$ROOT/Verification/oracle/p10_wl_ref.py" --repo-root "$ROOT" --out "$OUT" > "$OUT/mut/ref.log" 2>&1 \
    || { echo "reference vector generation FAILED (see $OUT/mut/ref.log)"; exit 1; }
fi
SRCS=("$ROOT/Verification/engine/tb_p10_weight_loader.v" "$ROOT/Verification/engine/p10_wl_ddr_model.v"
      "$ROOT/Verification/engine/p10_wl_ref_dut.v" "$ROOT/src/rtl_canonical/eits_weight_bank.v"
      "$ROOT/src/rtl_canonical/eits_weight_bank_core_guarded.v" "$PRIM")

# name  BULK  PHASES(hex)  [F]   (the phase mask only selects where the bug is expected to show; the same checks run in the
# full flow; F = run without +QUICK, i.e. the complete layer sweep, for bugs that need many different requests)
typeset -a TABLE
TABLE=(
 "CONTROL 1 1ff"
 "WIDX 1 01"          "LASTOFF 1 01"        "KEEP 1 01"          "REQ7 1 01"          "OUT5 1 03"
 "OUT_EARLY 1 03"     "ADDR_LAST 1 01"      "4K_SPLIT 1 01 F"      "WORDS 1 01"         "TAGSWAP 1 01"
 "BEAT_SWAP 1 01"     "LOAD_MODE 1 01"      "COMPUTE_TAGS 1 01"  "REL_TAG0 1 01"      "COMPUTE_EARLY 1 01"
 "NOCOMPUTE 1 01"     "DONE_EARLY 1 01"     "DONE_ERR 1 01"      "NOPROG 1 01"        "SLOW 1 01"
 "REL_SLOW 1 01"      "LOADDONE_NOPOP 1 01" "PF_BIAS 1 01"       "PF_MULT 1 01"       "PF_SHIFT 1 01"
 "PF_4BEAT 1 01"      "PF_NOALIGN 1 01"     "PF_UNSTABLE 1 01"   "DONE_DROP 1 20"     "B2B_SLOW 1 20"
 "SKID_DROP 1 05"     "FIFO_OVERFLOW 1 04"  "IDX_STALL 1 04"     "CMD_DROP 1 04"
 "DMA_TO_HI 1 40"     "DMA_TO_LO 1 40"      "BTO_HI 1 40"        "BTO_LO 1 40"        "NOERR 1 40"
 "ERRCODE 1 40"       "ERR_LATE 1 40"       "LASTIGN 1 40"       "NOFREE 1 40"        "NOFREE_SOFT 1 40"
 "NOFREE_LATE 1 40"   "ABORT 1 40"          "POST_FAULT_REQ 1 40" "FAULT_NOSTICKY 1 40" "PROG_HB 1 40"
 "PROG_IDLE 1 01"     "RDY_COMB 1 44"       "REQRDY_COMB 1 01"   "RQ_STALL_FAULT 1 40" "RSP_TO 1 40"
 "RST_ST 1 80"        "RST_FAULT 1 c0"      "RST_DONE 1 80"      "RST_RQV 1 80"       "STALE_FIFO 1 80"
 "STALE_OUT 1 80"     "DONE_TWICE 1 01"     "FCODE_OVERWRITE 1 40"
 "LEG_ORDER 0 01"     "CONTROL0 0 41"
)

run_one() {
  local name=$1 bulk=$2 ph=$3 fl=${4:-}
  local qa=("${QUICKARG[@]}")
  [[ $fl == F ]] && qa=(+STOPFAIL)
  local d="$OUT/mut/$name"; mkdir -p $d
  local def=()
  [[ $name == CONTROL || $name == CONTROL0 ]] || def=(-DMUT_$name)
  iverilog -g2012 -Wno-timescale -DDUT_MODULE=p10_wl_ref_dut "${def[@]}" -P tb_p10_weight_loader.BULK=$bulk \
     -s tb_p10_weight_loader -o $d/tb.vvp "${SRCS[@]}" > $d/compile.log 2>&1 \
     || { echo "MUT $name: COMPILE-ERROR (see $d/compile.log)"; return; }
  ( cd $d && timeout 3000 vvp -n tb.vvp +VECDIR=$OUT/vec +PHASES=$ph "${qa[@]}" > run.log 2>&1 )
  local rc=$?
  local v=$(grep -E '^TB_P10_WEIGHT_LOADER: (PASS|FAIL)' $d/run.log | head -1)
  local first=$(grep -m1 'TB: ERROR' $d/run.log | cut -c1-150)
  if [[ $name == CONTROL || $name == CONTROL0 ]]; then
    if (( rc == 0 )) && [[ $v == *PASS* ]]; then echo "MUT $name: control PASSED ($v)"; else echo "MUT $name: control FAILED rc=$rc ($v) $first"; fi
  elif (( rc != 0 )) && [[ $v == *FAIL* ]]; then echo "MUT $name: KILLED ($first)"
  else echo "MUT $name: SURVIVED rc=$rc ($v)"; fi
}

typeset -a SEL
if (( ${#NAMES} )); then
  for n in $NAMES; do for e in $TABLE; do [[ ${e%% *} == $n ]] && SEL+=("$e"); done; done
else SEL=("${TABLE[@]}"); fi
(( ${#SEL} )) || { echo "no such mutant"; exit 2; }

: > $OUT/mut/summary.txt
running=0
for e in $SEL; do
  set -- ${=e}
  ( run_one $1 $2 $3 ${4:-} >> $OUT/mut/summary.txt ) &
  (( running++ ))
  if (( running >= JOBS )); then wait -n 2>/dev/null || wait; (( running-- )); fi
done
wait
sort $OUT/mut/summary.txt
killed=$(grep -c ': KILLED' $OUT/mut/summary.txt)
surv=$(grep -c ': SURVIVED\|COMPILE-ERROR' $OUT/mut/summary.txt)
ctl=$(grep -c 'control FAILED' $OUT/mut/summary.txt)
echo "WL-MUTANTS: killed=$killed survived=$surv total=$(( killed + surv )) control_failures=$ctl"
(( surv == 0 && ctl == 0 )) && exit 0 || exit 1
