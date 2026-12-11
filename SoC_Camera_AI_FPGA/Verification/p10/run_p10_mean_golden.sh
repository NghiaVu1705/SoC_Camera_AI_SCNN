#!/bin/zsh
# run_p10_mean_golden.sh - Verification plan VM-05b: the two P10 mean frontends against golden.
#   node 58 gap6 (helmet, MEAN36, eits_p10_mean6x6_frontend) and node 81 height_mean2 (OCR, MEAN2,
#   eits_p10_mean2_frontend) using the P10 MEAN36 and canonical MEAN2 vector modules. Expected values come from the golden
#   tensors ($EITS_GOLDEN, SHA-256 checked by golden_io.py) and an independent integer reference
#   (p10_mean_ref.py); the TB (tb_p10_mean_golden.v) has no arithmetic of its own.
#
# usage: run_p10_mean_golden.sh <OUTDIR>        everything is regenerated in <OUTDIR>, nothing else is written
#   env: EITS_FPGA_ROOT  package SoC_Camera_AI_FPGA (default: two levels above this file)
#        EITS_GOLDEN     golden directory (default of golden_io.py); absent = BLOCKED
#        MEAN_MUTANTS    1 (default) also runs the qualification mutants, each must FAIL the TB:
#                        19 observation mutants (the TB corrupts what it sees of the DUT) and 20 RTL mutants
#                        (one-fault copies of the DUT files made in <OUTDIR>); 0 = skip them
#                        A mutant that survives (TB still passes), is killed for the wrong reason (observation
#                        mutants carry a signature) or does not compile fails the run; an RTL mutant whose text
#                        pattern no longer matches the RTL is reported and not counted. (The canonical block zeroes a
#                        masked lane twice, so CV6 removes both gates; removing one is an equivalent mutant.)
#        MEAN_JOBS       parallel mutant simulations (default 2, max 4)
# Stages: 1 reference selftest, 2 program map (gen_p10_program.py), 3 vector generation (node discovery,
#   oracle-vs-golden, exhaustive/random sets), 4 Verilator -Wall lint of the TB, 5 Icarus compile, 6 simulation,
#   6b the same TB on Verilator (--binary --timing): identical log and dumps, 7 tensor-level golden compare of
#   the committed outputs, 8 observation mutants, 9 RTL mutants.
# Last line: 'P10_MEAN_GOLDEN: PASS checks=N errors=0' (rc 0), '... FAIL ...' (rc 1) or '... BLOCKED ...' (rc 4).
set -u
HERE=${0:A:h}
V=${HERE:h}
ROOT=${EITS_FPGA_ROOT:-${V:h}}
SRC=$ROOT/src
TB=$HERE/tb_p10_mean_golden.v
REF=$HERE/p10_mean_ref.py
GENPROG=$ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py
M6=$SRC/rtl_p10/eits_p10_mean6x6_frontend.v
M2=$SRC/rtl_p10/eits_p10_mean2_frontend.v
MV=$SRC/rtl_canonical/eits_mean_vector.v
MV6=$SRC/rtl_p10/eits_p10_mean_vector.v
JOBS=${MEAN_JOBS:-2}
[[ $JOBS == <1-4> ]] || JOBS=2
MUTANTS=${MEAN_MUTANTS:-1}
export PYTHONDONTWRITEBYTECODE=1

(( $# == 1 )) || { print -u2 "usage: $0 <OUTDIR>"; exit 64; }
mkdir -p "$1" || exit 64
OUT=${1:A}
PKG=${${ROOT:A}:h}
case $OUT in "$PKG"|"$PKG"/*) print -u2 "refusing to write inside the package: $OUT"; exit 64 ;; esac
mkdir -p "$OUT/logs" "$OUT/vec/dump" "$OUT/sim" "$OUT/prog/hex" "$OUT/mut" "$OUT/rtlmut" || exit 64
SUMMARY=$OUT/summary.txt
: > "$SUMMARY"

say() { print -r -- "$*" | tee -a "$SUMMARY"; }
blocked() { say "P10_MEAN_GOLDEN: BLOCKED $*"; exit 4; }
errors=0
checks=0
note_fail() { say "P10_MEAN_GOLDEN: stage $1 FAIL: $2"; (( errors++ )); }
final() {
  if (( errors == 0 )); then
    say "P10_MEAN_GOLDEN: PASS checks=$checks errors=0"; exit 0
  fi
  say "P10_MEAN_GOLDEN: FAIL checks=$checks errors=$errors"; exit 1
}
# number after 'checks=' in the last line of a log
last_checks() { local l; l=$(tail -1 "$1"); l=${l#*checks=}; print -r -- ${l%%[^0-9]*}; }

for t in iverilog vvp python3; do (( $+commands[$t] )) || blocked "$t not found in PATH"; done
for f in "$TB" "$REF" "$GENPROG" "$M6" "$M2" "$MV" "$MV6"; do [[ -r $f ]] || blocked "missing input file $f"; done
say "P10_MEAN_GOLDEN: out=$OUT root=$ROOT mutants=$MUTANTS jobs=$JOBS"
say "P10_MEAN_GOLDEN: tools: $(iverilog -V 2>&1 | head -1); $(python3 --version 2>&1); verilator: $( (( $+commands[verilator] )) && verilator --version 2>&1 | head -1 || print absent)"

# ---- 1 reference selftest
say "P10_MEAN_GOLDEN: [1] python3 -B p10_mean_ref.py selftest > logs/01_selftest.log"
python3 -B "$REF" selftest > "$OUT/logs/01_selftest.log" 2>&1; rc=$?
if (( rc != 0 )) || ! tail -1 "$OUT/logs/01_selftest.log" | grep -q "^P10_MEAN_REF_SELFTEST: PASS"; then
  note_fail 1 "reference selftest rc=$rc (logs/01_selftest.log)"; final
fi
n=$(last_checks "$OUT/logs/01_selftest.log"); (( checks += n ))
say "P10_MEAN_GOLDEN: [1] selftest PASS checks=$n"

# ---- 2 program map: every MEAN node is looked up in the 84-node program (op == MEAN)
say "P10_MEAN_GOLDEN: [2] python3 -B gen_p10_program.py --repo-root <root> --out prog/program.bundle --map prog/program.map.json --hex-dir prog/hex > logs/02_program.log"
python3 -B "$GENPROG" --repo-root "$ROOT" --out "$OUT/prog/program.bundle" --map "$OUT/prog/program.map.json" \
  --hex-dir "$OUT/prog/hex" > "$OUT/logs/02_program.log" 2>&1; rc=$?
(( rc == 0 )) || blocked "gen_p10_program.py failed rc=$rc (logs/02_program.log)"
say "P10_MEAN_GOLDEN: [2] $(tail -1 "$OUT/logs/02_program.log")"

# ---- 3 vectors
say "P10_MEAN_GOLDEN: [3] python3 -B p10_mean_ref.py gen --map prog/program.map.json --out vec > logs/03_gen.log"
python3 -B "$REF" gen --map "$OUT/prog/program.map.json" --out "$OUT/vec" > "$OUT/logs/03_gen.log" 2>&1; rc=$?
if (( rc == 3 )); then
  blocked "golden data not available: $(grep -m1 BLOCKED "$OUT/logs/03_gen.log") (logs/03_gen.log)"
fi
if (( rc != 0 )) || ! tail -1 "$OUT/logs/03_gen.log" | grep -q "^MEANREF: GEN PASS"; then
  note_fail 3 "vector generation rc=$rc: $(tail -1 "$OUT/logs/03_gen.log") (logs/03_gen.log)"; final
fi
grep "^MEANREF:" "$OUT/logs/03_gen.log" | cut -c1-230 | while IFS= read -r l; do say "P10_MEAN_GOLDEN: [3] $l"; done
l=$(tail -1 "$OUT/logs/03_gen.log"); l=${l#*element checks=}; n=${l%%,*}; (( checks += n ))

# ---- 4 Verilator -Wall lint of the TB with its DUT closure (only warnings located in the TB count)
if (( $+commands[verilator] )); then
  say "P10_MEAN_GOLDEN: [4] verilator --lint-only --timing -Wall -Wno-fatal --top-module tb_p10_mean_golden tb + DUT closure > logs/04_lint.log"
  verilator --lint-only --timing -Wall -Wno-fatal --top-module tb_p10_mean_golden "$TB" "$M6" "$M2" "$MV" "$MV6" \
    > "$OUT/logs/04_lint.log" 2>&1; rc=$?
  nw=$(grep -c "^%Warning.*tb_p10_mean_golden.v" "$OUT/logs/04_lint.log")
  ne=$(grep -c "^%Error" "$OUT/logs/04_lint.log")
  nall=$(grep -c "^%Warning" "$OUT/logs/04_lint.log")
  if (( rc != 0 || ne != 0 || nw != 0 )); then
    note_fail 4 "lint rc=$rc errors=$ne tb_warnings=$nw (logs/04_lint.log)"
  else
    (( checks += 1 ))
    say "P10_MEAN_GOLDEN: [4] lint PASS tb_warnings=0 errors=0 (warnings in the DUT closure: $((nall - nw)))"
  fi
else
  say "P10_MEAN_GOLDEN: [4] lint SKIPPED (verilator not found)"
fi

# ---- 5 compile
say "P10_MEAN_GOLDEN: [5] iverilog -g2012 -Wall -Wno-timescale -s tb_p10_mean_golden -o tb.vvp tb + both MEAN frontends and their vector cores > logs/05_compile.log"
iverilog -g2012 -Wall -Wno-timescale -s tb_p10_mean_golden -o "$OUT/tb.vvp" "$TB" "$M6" "$M2" "$MV" "$MV6" \
  > "$OUT/logs/05_compile.log" 2>&1; rc=$?
if (( rc != 0 )); then note_fail 5 "compile rc=$rc (logs/05_compile.log)"; final; fi
say "P10_MEAN_GOLDEN: [5] compile PASS (iverilog warnings: $(grep -c -i warning "$OUT/logs/05_compile.log"))"

# ---- 6 simulation
say "P10_MEAN_GOLDEN: [6] (cd sim && vvp -n ../tb.vvp +VECDIR=vec +DUMPDIR=vec/dump) > logs/06_sim.log"
( cd "$OUT/sim" && vvp -n "$OUT/tb.vvp" "+VECDIR=$OUT/vec" "+DUMPDIR=$OUT/vec/dump" ) > "$OUT/logs/06_sim.log" 2>&1; rc=$?
verdict=$(grep -E "^TB_P10_MEAN_GOLDEN: (PASS|FAIL)" "$OUT/logs/06_sim.log" | tail -1)
sim_ok=0
# every run of both run tables must have been executed and passed (a truncated run list must not pass)
runs_ok=1
for t in 6 2; do
  want=$(head -1 "$OUT/vec/m${t}_runs.txt" | cut -d' ' -f3)
  line=$(grep -E "^TB_P10_MEAN${t}: runs=" "$OUT/logs/06_sim.log" | tail -1)
  got=${line#*runs=}; got=${got%% *}
  ok=${line#*pass=}; ok=${ok%% *}
  if [[ $got != $want || $ok != $want ]]; then runs_ok=0; say "P10_MEAN_GOLDEN: [6] m$t: table has $want runs, TB executed ${got:-?} and passed ${ok:-?}"; fi
done
if (( rc == 0 && runs_ok )) && [[ $verdict == "TB_P10_MEAN_GOLDEN: PASS checks="*" errors=0" ]]; then
  sim_ok=1
  n=${verdict#*checks=}; n=${n%% *}; (( checks += n ))
  say "P10_MEAN_GOLDEN: [6] simulation PASS rc=0 | $verdict"
  grep -E "^TB_P10_MEAN[62]: runs=" "$OUT/logs/06_sim.log" | while IFS= read -r l; do say "P10_MEAN_GOLDEN: [6]   $l"; done
  grep -E "latency=" "$OUT/logs/06_sim.log" | head -4 | while IFS= read -r l; do say "P10_MEAN_GOLDEN: [6]   $l"; done
else
  note_fail 6 "simulation rc=$rc verdict='${verdict:-none}' (logs/06_sim.log)"
  grep -E "ERROR|FAIL" "$OUT/logs/06_sim.log" | head -8 | while IFS= read -r l; do say "P10_MEAN_GOLDEN: [6]   $l"; done
fi

# ---- 6b second simulator: the same TB and vectors built with Verilator (--binary --timing); the run log
#         (every RUN line, per-agent totals incl. cycle counts, verdict) and the committed-output dumps must be identical
if (( $+commands[verilator] && sim_ok )); then
  mkdir -p "$OUT/vl_dump"
  say "P10_MEAN_GOLDEN: [6b] verilator --binary --timing -Mdir vl -o tb_vl tb + DUTs > logs/06b_vl_build.log; (cd sim && vl/tb_vl +VECDIR=vec +DUMPDIR=vl_dump) > logs/06b_vl_sim.log"
  verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH --top-module tb_p10_mean_golden \
    -Mdir "$OUT/vl" -o tb_vl "$TB" "$M6" "$M2" "$MV" "$MV6" > "$OUT/logs/06b_vl_build.log" 2>&1 < /dev/null; rc=$?
  if (( rc != 0 )); then
    note_fail 6b "Verilator build rc=$rc (logs/06b_vl_build.log)"
  else
    ( cd "$OUT/sim" && "$OUT/vl/tb_vl" "+VECDIR=$OUT/vec" "+DUMPDIR=$OUT/vl_dump" ) > "$OUT/logs/06b_vl_sim.log" 2>&1 < /dev/null; rc=$?
    pick='^RUN |^TB_P10_MEAN[62]: runs=|^TB_P10_MEAN_GOLDEN: '
    if (( rc == 0 )) && diff <(grep -E "$pick" "$OUT/logs/06_sim.log") <(grep -E "$pick" "$OUT/logs/06b_vl_sim.log") > "$OUT/logs/06b_vl_diff.log" 2>&1 \
       && cmp -s "$OUT/vec/dump/m6_dump.txt" "$OUT/vl_dump/m6_dump.txt" && cmp -s "$OUT/vec/dump/m2_dump.txt" "$OUT/vl_dump/m2_dump.txt"; then
      (( checks += 1 ))
      say "P10_MEAN_GOLDEN: [6b] Verilator PASS: $(grep -c '^RUN ' "$OUT/logs/06b_vl_sim.log") RUN lines, totals, verdict and both output dumps identical to Icarus"
    else
      note_fail 6b "Verilator rc=$rc or log/dump differs from Icarus (logs/06b_vl_diff.log)"
    fi
  fi
elif (( sim_ok )); then
  say "P10_MEAN_GOLDEN: [6b] second-simulator run SKIPPED (verilator not found)"
fi

# ---- 7 tensor-level golden compare of what the DUTs committed
say "P10_MEAN_GOLDEN: [7] python3 -B p10_mean_ref.py check --map prog/program.map.json --vec vec --dump vec/dump > logs/07_tensor.log"
python3 -B "$REF" check --map "$OUT/prog/program.map.json" --vec "$OUT/vec" --dump "$OUT/vec/dump" \
  > "$OUT/logs/07_tensor.log" 2>&1; rc=$?
if (( rc == 0 )) && tail -1 "$OUT/logs/07_tensor.log" | grep -q "^P10_MEAN_TENSOR: PASS"; then
  n=$(last_checks "$OUT/logs/07_tensor.log"); (( checks += n ))
  say "P10_MEAN_GOLDEN: [7] $(tail -1 "$OUT/logs/07_tensor.log")"
else
  note_fail 7 "tensor compare rc=$rc: $(grep -m1 'TENSOR: FAIL' "$OUT/logs/07_tensor.log") (logs/07_tensor.log)"
fi

# ---- 8/9 qualification mutants: every one must make the TB FAIL
OBS=(
'1::lane value corrupted::node=[0-9]+ c=[0-9]+ y=0 x=[0-9]+ got=-?[0-9]+ exp=-?[0-9]+'
'2::group/col label corrupted::out_(group|col) got='
'3::out_mask corrupted::out_mask got='
'4::out_tag corrupted::out_tag got='
'5::out_error corrupted::out_error got='
'6::out_valid dropped under backpressure::out_valid dropped while out_ready was low'
'7::payload changed under backpressure::output payload changed while out_ready was low'
'8::fault stuck low::fault not asserted after a negative lane was presented'
'9::spurious fault::fault asserted'
'10::done never asserted::done/busy not settled'
'11::busy stuck high::busy high while idle'
'12::in_ready high while idle::input beat accepted while busy=0'
'13::ghost duplicate output beat::node=[0-9]+ c=[0-9]+|out_(group|col) got=|out_valid dropped'
'14::reset does not reach the DUT::(busy|out_valid|fault|done) high after reset|TIMEOUT'
'15::group/col stuck at 0::out_(group|col) got='
'17::tag dropped::out_tag got='
'18::mask forced to FFF::out_mask got='
'19::masked lanes not zeroed::node=[0-9]+ c=[0-9]+ y=0'
'20::input stalled after 100 beats::TIMEOUT|node=[0-9]+ c=[0-9]+'
)
typeset -a pids
pool_wait_slot() { while (( ${#pids} >= JOBS )); do wait ${pids[1]} 2>/dev/null; pids=(${pids[2,-1]}); done; }
pool_drain() { local p; for p in $pids; do wait $p 2>/dev/null; done; pids=(); }

# judge <label> <description> <logfile> <rcfile> [signature regex]; prints the verdict line, returns 0 when killed
judge_mutant() {
  local label=$1 desc=$2 log=$3 rcf=$4 sig=${5:-} rc first
  rc=$(cat "$rcf" 2>/dev/null || print 99)
  first=$(grep -m1 "ERROR" "$log" | cut -c1-150)
  if (( rc == 0 )); then
    say "P10_MEAN_GOLDEN:   $label SURVIVED ($desc): the TB still passes"; return 1
  fi
  if ! grep -q "^TB_P10_MEAN_GOLDEN: FAIL" "$log"; then
    say "P10_MEAN_GOLDEN:   $label ABNORMAL ($desc): rc=$rc without a FAIL verdict"; return 1
  fi
  if [[ -n $sig ]] && ! grep -Eq -- "$sig" "$log"; then
    say "P10_MEAN_GOLDEN:   $label WRONG-SIGNATURE ($desc): failed, but not with /$sig/; first: $first"; return 1
  fi
  say "P10_MEAN_GOLDEN:   $label killed ($desc) | $first"; return 0
}

if [[ $MUTANTS == 1 && $sim_ok == 1 ]]; then
  say "P10_MEAN_GOLDEN: [8] observation mutants: vvp -n tb.vvp +VECDIR=vec +MUT=<n> +MAXERR=3 (each must FAIL with its signature)"
  killed=0; total=0
  for m in $OBS; do
    id=${m%%::*}; rest=${m#*::}; desc=${rest%%::*}
    pool_wait_slot
    ( cd "$OUT/sim" && vvp -n "$OUT/tb.vvp" "+VECDIR=$OUT/vec" "+MUT=$id" "+MAXERR=3" > "$OUT/mut/obs_$id.out" 2>&1; print -r -- $? > "$OUT/mut/obs_$id.rc" ) &
    pids+=($!)
  done
  pool_drain
  for m in $OBS; do
    id=${m%%::*}; rest=${m#*::}; desc=${rest%%::*}; sig=${rest#*::}
    (( total++ ))
    if judge_mutant "obs-$id" "$desc" "$OUT/mut/obs_$id.out" "$OUT/mut/obs_$id.rc" "$sig"; then (( killed++ )); fi
  done
  if (( killed == total )); then (( checks += killed )); say "P10_MEAN_GOLDEN: [8] observation mutants: $killed/$total killed"
  else note_fail 8 "observation mutants: $killed/$total killed"; fi

  say "P10_MEAN_GOLDEN: [9] RTL mutants: python3 -B p10_mean_ref.py rtlmut --src <src> --out rtlmut, then one TB build per mutant (must FAIL)"
  python3 -B "$REF" rtlmut --src "$SRC" --out "$OUT/rtlmut" > "$OUT/logs/09_rtlmut.log" 2>&1; rc=$?
  if (( rc != 0 )); then
    note_fail 9 "rtlmut generation rc=$rc (logs/09_rtlmut.log)"
  else
    killed=0; total=0
    typeset -a mids
    mids=()
    while read -r id key mpath desc; do      # (never name a variable 'path': zsh ties it to PATH)
      [[ $id == NOT-APPLIED ]] && { say "P10_MEAN_GOLDEN:   RTL mutant $key not applied (RTL text changed): $mpath $desc - not counted"; continue; }
      [[ -z ${id:-} ]] && continue
      f6=$M6; f2=$M2; fv=$MV; fv6=$MV6
      case $key in m6) f6=$mpath ;; m2) f2=$mpath ;; mv) fv=$mpath ;; mv6) fv6=$mpath ;; esac
      iverilog -g2012 -Wall -Wno-timescale -s tb_p10_mean_golden -o "$OUT/rtlmut/$id/tb.vvp" "$TB" "$f6" "$f2" "$fv" "$fv6" \
        > "$OUT/rtlmut/$id/compile.out" 2>&1 < /dev/null
      if (( $? != 0 )); then say "P10_MEAN_GOLDEN:   rtl-$id ABNORMAL: mutant does not compile"; (( total++ )); continue; fi
      mids+=("$id::${desc//_/ }")
      pool_wait_slot
      ( cd "$OUT/sim" && vvp -n "$OUT/rtlmut/$id/tb.vvp" "+VECDIR=$OUT/vec" "+MAXERR=3" > "$OUT/rtlmut/$id/sim.out" 2>&1 < /dev/null; print -r -- $? > "$OUT/rtlmut/$id/sim.rc" ) &
      pids+=($!)
    done < "$OUT/rtlmut/manifest.txt"
    pool_drain
    for m in $mids; do
      id=${m%%::*}; desc=${m#*::}
      (( total++ ))
      if judge_mutant "rtl-$id" "$desc" "$OUT/rtlmut/$id/sim.out" "$OUT/rtlmut/$id/sim.rc"; then (( killed++ )); fi
    done
    if (( killed == total && total > 0 )); then (( checks += killed )); say "P10_MEAN_GOLDEN: [9] RTL mutants: $killed/$total killed"
    else note_fail 9 "RTL mutants: $killed/$total killed"; fi
  fi
elif [[ $MUTANTS == 1 ]]; then
  say "P10_MEAN_GOLDEN: [8][9] mutants skipped: the baseline simulation did not pass"
else
  say "P10_MEAN_GOLDEN: [8][9] mutants skipped (MEAN_MUTANTS=0)"
fi
final
