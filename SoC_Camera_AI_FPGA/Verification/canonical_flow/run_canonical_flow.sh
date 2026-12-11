#!/bin/zsh
# Canonical conv-flow harness, whole matrix with its own judge (Verification plan VC-01b).
# tb_flow.v drives the UNMODIFIED canonical conv_parent_adapter, conv_tile_controller, source_hub,
# weight_bank and shared_numeric_domain on the vendor BSRAM model (prim_sim.v); a synchronous FSM
# in the TB plays loader and executor, and the expected values come from a plain conv + RNE
# reference on the un-packed tensors (synthetic layers and the shipped weights of 11 real nodes).
#
# usage: run_canonical_flow.sh <OUTDIR>        build and run the whole matrix in OUTDIR
#        run_canonical_flow.sh --selftest      judge/matrix self-test, no simulation
#   env: EITS_FPGA_ROOT, GOWIN, PRIM, EITS_PINS as run_case.sh
#        CF_JOBS      parallel runs (default 4)
#        CF_KEEP_VVP  1 = keep the .vvp of every run (default: only runs with an unexpected verdict)
#
# The matrix has 40 judged runs, each with an expectation the runner checks itself:
#   layer     21 positive layers (10 synthetic, 11 with shipped weights): FLOW: PASS checks=<N> errors=0
#   variant   13 positive variants (prefetch, BULK256, quiescent alternative, byte-lane load beats,
#             symmetric dw stride swap, whole-word beats on the p10 DPB model): same PASS line
#   negative   6 variants that reproduce wiring bugs of the old engine top or a wrong memory model;
#             each must FAIL with its documented signature (a negative that passes, or fails
#             differently, is an error of the harness)
# The 2 runs on src/rtl_p10/sim/DPB.v (wrong byte-enable model) exist only while that file does;
# otherwise they are reported as SKIP and are not counted.
# Last line: 'CANONICAL_FLOW: PASS checks=N errors=0' (N = judged runs), rc 0; FAIL rc 1; BLOCKED rc 4.
set -u
HERE=${0:A:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
PINS=${EITS_PINS:-${HERE:h}/pins}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PRIM=${PRIM:-$GOWIN/simlib/gw5a/prim_sim.v}
JOBS=${CF_JOBS:-4}
[[ $JOBS == <1-> ]] || JOBS=4

# Row: kind|label|case|iverilog defines|tag|env assignments|needs|expect
#   label   prefix of the line in summary_raw.txt (same text as the original run_all.sh output)
#   needs   dpb = needs src/rtl_p10/sim/DPB.v
#   expect  P:<checks>  verdict 'FLOW: PASS checks=<checks> errors=0'
#           F:<ERE>     verdict line must match the regular expression (documented failure signature)
# Rows starting with '#' are section comments copied into summary_raw.txt.
RE_QUIESCENT='^FLOW: FAIL watchdog st=12 tc\.phase=2 par\.phase=2 cyc=30000$'
RE_CAND_ZERO='^FLOW: FAIL watchdog st=12 tc\.phase=9 par\.phase=2 cyc=30000$'
RE_OUTPHASE='^FLOW: FAIL canonical fault cyc=[0-9]+ st=12 tc\.phase=10 hub=0\(code 0\) tcW=1 tcO=0 tc_code=6 parW=0 parO=0 par_code=0 ndW=0 ndO=0 nd_code=0 rqW=0 rqO=0 rq_code=0 rqfault=0 maccoh=0$'
RE_SWAP_DW_S21='^FLOW: FAIL checks=96 errors=96$'
RE_DPB_SPLIT='^FLOW: FAIL checks=366 errors=188$'
ROWS=(
'# positive: synthetic layers (one per layout / stride / output format)'
'layer||dense||pos|||P:366'
'layer||dense128||pos|||P:128'
'layer||dense_raw||pos|||P:128'
'layer||dense_s1||pos|||P:216'
'layer||dw_s1||pos|||P:256'
'layer||dw_s2||pos|||P:256'
'layer||dw_s21||pos|||P:96'
'layer||stem||pos|||P:384'
'layer||stem_gray||pos|||P:128'
'layer||ocr||pos|||P:40'
'# positive: shipped weights (rows192.bin + params_g12.bin) of real nodes'
'layer||r_coarse_stem||pos|||P:256'
'layer||r_ocr_stem||pos|||P:256'
'layer||r_coarse_s2_dw||pos|||P:256'
'layer||r_ocr_b3_dw||pos|||P:96'
'layer||r_coarse_s5_b1_dw||pos|||P:144'
'layer||r_coarse_s2_pw||pos|||P:256'
'layer||r_helmet_b4_pw||pos|||P:144'
'layer||r_coarse_s5_b1_pw1||pos|||P:144'
'layer||r_coarse_vehicle_head||pos|||P:128'
'layer||r_coarse_spike_proj||pos|||P:216'
'layer||r_ocr_context||pos|||P:24'
'# positive variants: prefetch the other pool, BULK256 on the core, quiescent alternative, byte-lane load beats'
'variant||dense|-DPREFETCH|pf|||P:366'
'variant||ocr|-DPREFETCH|pf|||P:40'
'variant||stem|-DPREFETCH|pf|||P:384'
'variant||dw_s2|-DPREFETCH|pf|||P:256'
'variant||dense|-DBULK256|bulk|||P:366'
'variant||ocr|-DBULK256|bulk|||P:40'
'variant||dense|-DQUIESCENT_EXPR2|q2|||P:366'
'variant|SPLIT=1|dense||split|SPLIT=1||P:366'
'variant|SPLIT=1|dw_s2||split|SPLIT=1||P:256'
'variant|SPLIT=1|stem||split|SPLIT=1||P:384'
'variant|SPLIT=1|ocr||split|SPLIT=1||P:40'
'# negative: reproduce the wiring of src/rtl_p10/eits_engine_top_full.v (expected to FAIL)'
"negative||dense|-DQUIESCENT_EXPR|q|||F:$RE_QUIESCENT"
"negative||dense|-DCAND_ZERO|cz|||F:$RE_CAND_ZERO"
"negative||dw_s1|-DCAND_ZERO|cz|||F:$RE_CAND_ZERO"
"negative||dense|-DOUTPHASE_CONST|op|||F:$RE_OUTPHASE"
"negative||dw_s21|-DSWAP_DW_STRIDE|sw|||F:$RE_SWAP_DW_S21"
# stride 2x2 is symmetric: swapping sh2/sw2 changes nothing, the run is documented as PASSING
'variant||dw_s2|-DSWAP_DW_STRIDE|sw|||P:256'
'# memory model: src/rtl_p10/sim/DPB.v instead of the vendor prim_sim.v'
'variant|MODEL=p10|dense||p10|MODEL=p10|dpb|P:366'
"negative|MODEL=p10 SPLIT=1|dense||p10split|MODEL=p10 SPLIT=1|dpb|F:$RE_DPB_SPLIT"
)

JMSG=""
# judge <expect> <rc of run_case.sh> <verdict line>; sets JMSG; status 0 = expectation met
judge() {
  local expect=$1 rc=$2 line=$3 want re
  case $expect in
    P:*)
      want="FLOW: PASS checks=${expect#P:} errors=0"
      if (( rc == 0 )) && [[ $line == "$want" ]]; then JMSG="PASS as expected"; return 0; fi
      JMSG="expected '$want' (rc 0), got rc=$rc: $line"; return 1 ;;
    F:*)
      re=${expect#F:}
      if (( rc == 1 )) && [[ $line =~ $re ]]; then JMSG="FAIL as expected"; return 0; fi
      if (( rc == 0 )); then JMSG="NEGATIVE PASSED UNEXPECTEDLY: $line"
      else JMSG="expected FAIL signature /$re/ (rc 1), got rc=$rc: $line"; fi
      return 1 ;;
  esac
  JMSG="bad expectation '$expect'"; return 1
}

selftest() {
  local checks=0 errors=0 r
  t() {   # t <want 0|1> <expect> <rc> <line>
    local want=$1; shift
    judge "$@"; r=$?
    (( checks++ ))
    if (( r != want )); then (( errors++ )); print "  FAIL: judge($*) returned $r, wanted $want: $JMSG"; fi
  }
  t 0 'P:366' 0 'FLOW: PASS checks=366 errors=0'
  t 1 'P:366' 0 'FLOW: PASS checks=365 errors=0'
  t 1 'P:366' 0 'FLOW: PASS checks=367 errors=0'
  t 1 'P:366' 0 'FLOW: PASS checks=0 errors=0'
  t 1 'P:366' 1 'FLOW: FAIL checks=366 errors=3'
  t 1 'P:366' 1 'FLOW: PASS checks=366 errors=0'
  t 1 'P:366' 5 'NO VERDICT (verdict lines: 0, last FLOW line: none)'
  t 1 'P:366' 3 'COMPILE FAIL (see x)'
  t 1 'P:366' 2 'GEN FAIL (see x)'
  t 1 'P:366' 4 'BLOCKED: missing vendor model'
  t 0 "F:$RE_SWAP_DW_S21" 1 'FLOW: FAIL checks=96 errors=96'
  t 1 "F:$RE_SWAP_DW_S21" 1 'FLOW: FAIL checks=96 errors=95'
  t 1 "F:$RE_SWAP_DW_S21" 0 'FLOW: PASS checks=96 errors=0'
  t 1 "F:$RE_SWAP_DW_S21" 5 'NO VERDICT (vvp rc=1)'
  t 1 "F:$RE_SWAP_DW_S21" 3 'COMPILE FAIL (see x)'
  t 1 "F:$RE_SWAP_DW_S21" 4 'BLOCKED: missing memory model'
  t 0 "F:$RE_QUIESCENT" 1 'FLOW: FAIL watchdog st=12 tc.phase=2 par.phase=2 cyc=30000'
  t 1 "F:$RE_QUIESCENT" 1 'FLOW: FAIL watchdog st=12 tc.phase=9 par.phase=2 cyc=30000'
  t 0 "F:$RE_OUTPHASE" 1 'FLOW: FAIL canonical fault cyc=1038 st=12 tc.phase=10 hub=0(code 0) tcW=1 tcO=0 tc_code=6 parW=0 parO=0 par_code=0 ndW=0 ndO=0 nd_code=0 rqW=0 rqO=0 rq_code=0 rqfault=0 maccoh=0'
  t 1 "F:$RE_OUTPHASE" 1 'FLOW: FAIL canonical fault cyc=1038 st=12 tc.phase=10 hub=0(code 0) tcW=0 tcO=1 tc_code=6 parW=0 parO=0 par_code=0 ndW=0 ndO=0 nd_code=0 rqW=0 rqO=0 rq_code=0 rqfault=0 maccoh=0'
  t 1 'X:what' 0 'FLOW: PASS checks=1 errors=0'
  # a negative judged only on the verdict text must not be accepted from a PASS line
  t 1 "F:$RE_DPB_SPLIT" 0 'FLOW: PASS checks=366 errors=0'
  # matrix shape: 21 layers, 13 positive variants, 6 negatives; every expectation is well formed
  local nl=0 nv=0 nn=0 nj=0 row
  local -a f
  for row in $ROWS; do
    [[ $row == '#'* ]] && continue
    f=("${(@s:|:)row}")
    (( ${#f} == 8 )) || { (( errors++ )); print "  FAIL: row has ${#f} fields: $row"; }
    (( nj++ ))
    case $f[1] in layer) (( nl++ ));; variant) (( nv++ ));; negative) (( nn++ ));; *) (( errors++ )); print "  FAIL: kind '$f[1]'";; esac
    case $f[8] in
      P:<->) ;;
      F:*) [[ x =~ ${f[8]#F:} ]]; (( $? <= 1 )) || { (( errors++ )); print "  FAIL: bad regex in row $row"; } ;;
      *) (( errors++ )); print "  FAIL: bad expectation in row $row" ;;
    esac
    [[ $f[7] == (dpb|) ]] || { (( errors++ )); print "  FAIL: needs '$f[7]'"; }
  done
  (( checks += 4 + nj ))
  (( nl == 21 )) || { (( errors++ )); print "  FAIL: $nl positive layers, want 21"; }
  (( nv == 13 )) || { (( errors++ )); print "  FAIL: $nv positive variants, want 13"; }
  (( nn == 6 )) || { (( errors++ )); print "  FAIL: $nn negative variants, want 6"; }
  (( nj == 40 )) || { (( errors++ )); print "  FAIL: $nj rows, want 40"; }
  print "CANONICAL_FLOW selftest: $([[ $errors == 0 ]] && print PASS || print FAIL) checks=$checks errors=$errors"
  return $(( errors != 0 ))
}

[[ ${1:-} == --selftest ]] && { selftest; exit $?; }
(( $# == 1 )) || { sed -n '2,23p' "$0"; exit 2; }
OUT=${1:a}
mkdir -p "$OUT/runs" || exit 2
rm -f "$OUT"/runs/*.res(N) "$OUT/summary_raw.txt" "$OUT/verdicts.txt"
say() { print -r -- "$*" | tee -a "$OUT/verdicts.txt"; }
block() { say "BLOCKED: $1"; say "CANONICAL_FLOW: BLOCKED"; exit 4; }

for t in iverilog vvp python3 shasum; do (( $+commands[$t] )) || block "$t not found in PATH"; done
[[ -r $PRIM ]] || block "vendor model prim_sim.v not found at $PRIM"
[[ -r $PINS/prim_sim.sha256 ]] || block "pin file $PINS/prim_sim.sha256 not found"
got=$(shasum -a 256 "$PRIM" | cut -c1-64); want=$(cut -c1-64 "$PINS/prim_sim.sha256")
[[ $got == $want ]] || block "vendor model SHA-256 mismatch (got $got, pinned $want)"
[[ -d $ROOT/src/rtl_canonical ]] || block "canonical RTL directory $ROOT/src/rtl_canonical not found"
say "vendor model $PRIM"
say "  SHA-256 $got matches pins/prim_sim.sha256"
say "iverilog: $(iverilog -V 2>&1 | head -1)"
export EITS_FPGA_ROOT="$ROOT" PRIM
gen_check=$(python3 -B "$HERE/gen_real.py" --selfcheck 2>&1); gen_rc=$?
say "${gen_check##*$'\n'}"
if (( gen_rc != 0 )); then
  print -r -- "$gen_check" | tee -a "$OUT/verdicts.txt"
  say "CANONICAL_FLOW: FAIL checks=0 errors=1 (generator selfcheck)"; exit 1
fi

dpb_present=0; [[ -r $ROOT/src/rtl_p10/sim/DPB.v ]] && dpb_present=1
typeset -a RUN        # rows that are executed: "<serial>|<row>"
serial=0
for row in $ROWS; do
  [[ $row == '#'* ]] && continue
  (( serial++ ))
  RUN+=("$serial|$row")
done
total=$serial

run_row() {           # run_row <serial> <row>   (background job; writes <serial>.res)
  local n=$1
  local -a f defl envl
  f=("${(@s:|:)2}")
  local case_=$f[3] defs=$f[4] tag=$f[5] envs=$f[6]
  defl=(${=defs}); envl=(${=envs})
  local dir="$OUT/runs/${(l:2::0:)n}_${tag}_$case_" line rc
  line=$(env TAG=$tag "${envl[@]}" zsh "$HERE/run_case.sh" "$dir" $case_ "${defl[@]}" -DSHORT_WD 2> "$dir.err")
  rc=$?
  print -r -- "$rc|$line" > "$OUT/runs/${(l:2::0:)n}.res"
}

# execute in batches of $JOBS (the runs are independent: every run has its own directory)
typeset -a todo
for item in $RUN; do
  f=("${(@s:|:)${item#*|}}")
  if [[ $f[7] == dpb ]] && (( ! dpb_present )); then continue; fi
  todo+=("$item")
done
say "running ${#todo} of $total matrix rows, $JOBS at a time"
i=0
for item in $todo; do
  run_row "${item%%|*}" "${item#*|}" &
  (( ++i % JOBS == 0 )) && wait
done
wait

# judge in matrix order
integer n_judged=0 n_err=0 n_blocked=0 n_skip=0 serial=0
typeset -A tally_n tally_ok
tally_n=(layer 0 variant 0 negative 0); tally_ok=(layer 0 variant 0 negative 0)
first_block=""
for row in $ROWS; do
  if [[ $row == '#'* ]]; then print -r -- "$row" >> "$OUT/summary_raw.txt"; continue; fi
  (( serial++ ))
  f=("${(@s:|:)row}")
  kind=$f[1]; label=$f[2]; case_=$f[3]; defs=$f[4]; needs=$f[7]; expect=$f[8]
  name="$case_${defs:+ $defs}${label:+  [$label]}"
  if [[ $needs == dpb ]] && (( ! dpb_present )); then
    (( n_skip++ ))
    say "$(printf '[%02d/%d] SKIP    %-8s %s: src/rtl_p10/sim/DPB.v is not present (wrong byte-enable model removed)' $serial $total $kind "$name")"
    print -r -- "$label $case_${defs:+ $defs} => SKIPPED (src/rtl_p10/sim/DPB.v not present)" >> "$OUT/summary_raw.txt"
    continue
  fi
  resf="$OUT/runs/${(l:2::0:)serial}.res"
  if [[ -r $resf ]]; then res=$(<"$resf"); else res="5|NO RESULT (run did not finish)"; fi
  rc=${res%%|*}; line=${res#*|}
  print -r -- "$label $case_${defs:+ $defs} => $line" >> "$OUT/summary_raw.txt"
  if (( rc == 4 )); then
    (( n_blocked++ )); [[ -n $first_block ]] || first_block=$line
    say "$(printf '[%02d/%d] BLOCKED %-8s %s: %s' $serial $total $kind "$name" "$line")"
    continue
  fi
  (( n_judged++ )); (( tally_n[$kind]++ ))
  if judge "$expect" "$rc" "$line"; then
    (( tally_ok[$kind]++ ))
    say "$(printf '[%02d/%d] OK      %-8s %s: %s -> %s' $serial $total $kind "$name" "$JMSG" "$line")"
    # the .vvp (17 MB each) is only worth keeping for a run that needs debugging
    [[ -n ${CF_KEEP_VVP:-} ]] || rm -f "$OUT/runs/${(l:2::0:)serial}_${f[5]}_$case_"/tb_*.vvp(N)
  else
    (( n_err++ ))
    say "$(printf '[%02d/%d] ERROR   %-8s %s: %s' $serial $total $kind "$name" "$JMSG")"
  fi
done

say "canonical_flow summary (runs in $OUT/runs, raw lines in summary_raw.txt)"
say "  positive layers   : ${tally_ok[layer]}/${tally_n[layer]} PASS as expected"
say "  positive variants : ${tally_ok[variant]}/${tally_n[variant]} as expected (PASS; includes 'dw_s2 -DSWAP_DW_STRIDE', symmetric stride)"
say "  negative variants : ${tally_ok[negative]}/${tally_n[negative]} FAIL with the documented signature"
say "  skipped           : $n_skip"
say "  elapsed           : ${SECONDS}s with $JOBS parallel runs"
if (( n_blocked > 0 )); then say "BLOCKED: $first_block"; say "CANONICAL_FLOW: BLOCKED"; exit 4; fi
if (( n_err == 0 )); then say "CANONICAL_FLOW: PASS checks=$n_judged errors=0"; exit 0; fi
say "CANONICAL_FLOW: FAIL checks=$n_judged errors=$n_err"; exit 1
