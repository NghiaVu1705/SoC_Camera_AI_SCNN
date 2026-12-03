#!/bin/zsh
# Independent DV runner for eits_p10_record_loader (Verification Plan VM-11, lane VA).
#
# usage: run_p10_record_loader.sh <OUTDIR>
#        run_p10_record_loader.sh --mutants <OUTDIR>   TB qualification: 48 mutants of the DUT text (checks removed,
#                                                      wires broken); every 'kill' mutant must make the TB FAIL, the
#                                                      'survive' ones (checks the spec does not require) must not
#
# Everything the TB needs is regenerated into <OUTDIR> (never into the package):
#   <OUTDIR>/bundle   program + record bundle of the CURRENT generators (gen_p10_bundle.sh, which runs
#                     gen_p10_records.py --check --check-identity-overlay, CR-P0-05 condition (c))
#   <OUTDIR>/vec      memory images, expected words, layout and case table of p10_rl_ref.py (selftest first)
# The TB is compiled twice from the same source:
#   full     default TIMEOUT_CYCLES (65535): directed cases, DMA error / last sweeps, reset sweeps,
#            clear / credit / request FIFO, randomised scenarios
#   timeout  TIMEOUT_CYCLES=8192: no spurious timeout on slow DMA, silent DMA at every request, truncated
#            bursts, never-accepted request
# and the two simulations run concurrently (2 processes).  The last line is the verdict.
#
# env:  EITS_FPGA_ROOT   package SoC_Camera_AI_FPGA (default: two levels above this file)
#       RL_BUNDLE_DIR    reuse a directory that already holds records.bundle (skips bundle generation)
#       RL_BUNDLE_OPTS   options of gen_p10_bundle.sh (default: --no-golden --no-c-check --no-repro)
#       RL_SCALE         full (default) | quick (about a quarter of the directed cases)
#       RL_SEED          seed of the case generator (default 1)
#       RL_TMO           TIMEOUT_CYCLES of the timeout run (default 8192)
#       RL_MUT_JOBS      parallel simulations of --mutants (default 2); RL_MUT_IDS="M00 M01 ..." selects mutants
# Exit status: 0 PASS, 1 FAIL (a simulation failed), 2 generator/selftest/compile problem, 4 BLOCKED (tool missing)
set -u
HERE=${0:A:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
RTL="$ROOT/src/rtl_p10"
MUT=0
if [[ ${1:-} == --mutants ]]; then MUT=1; shift; fi
(( $# >= 1 )) || { print -u2 "usage: $0 [--mutants] <OUTDIR>"; exit 64; }
mkdir -p "$1" || { echo "p10_record_loader: FAIL cannot create $1"; exit 2; }
OUT=${1:A}
PKG=${ROOT:h:A}
case "$OUT" in "$PKG"|"$PKG"/*) echo "p10_record_loader: FAIL refusing to write inside the package: $OUT"; exit 2 ;; esac
case "$OUT" in *" "*) echo "p10_record_loader: FAIL OUTDIR must not contain blanks (plusargs): $OUT"; exit 2 ;; esac

rm -f "$OUT"/rc_*.txt(N) "$OUT"/run_*.log(N)     # no verdict of an earlier run may be mistaken for this one
for t in iverilog vvp python3 sh; do
  (( $+commands[$t] )) || { echo "p10_record_loader: BLOCKED: $t not found in PATH"; exit 4; }
done
[[ -r $RTL/eits_p10_record_loader.v ]] || { echo "p10_record_loader: BLOCKED: $RTL/eits_p10_record_loader.v missing"; exit 4; }
export PYTHONDONTWRITEBYTECODE=1

# ------------------------------------------------------------------ bundle
if [[ -n ${RL_BUNDLE_DIR:-} ]]; then
  BUNDLE=${RL_BUNDLE_DIR:A}
  echo "p10_record_loader: using bundle in $BUNDLE (RL_BUNDLE_DIR)"
else
  BUNDLE="$OUT/bundle"
  GEN="$ROOT/firmware/target/ae350_smoke/tools/gen_p10_bundle.sh"
  [[ -r $GEN ]] || { echo "p10_record_loader: BLOCKED: $GEN missing"; exit 4; }
  echo "p10_record_loader: generating the bundle ($GEN ${RL_BUNDLE_OPTS:---no-golden --no-c-check --no-repro})"
  sh "$GEN" ${=RL_BUNDLE_OPTS:---no-golden --no-c-check --no-repro} "$BUNDLE" > "$OUT/gen_bundle.log" 2>&1
  rc=$?
  if (( rc != 0 )); then
    tail -5 "$OUT/gen_bundle.log"
    echo "p10_record_loader: FAIL bundle generation rc=$rc (log $OUT/gen_bundle.log)"; exit 2
  fi
  grep -E "P10-RECORD: (CHECK PASS|IDENTITY_OVERLAY PASS|wrote .*records.bundle)" "$OUT/gen_bundle.log" | cut -c1-200
fi
[[ -r $BUNDLE/records.bundle ]] || { echo "p10_record_loader: FAIL $BUNDLE/records.bundle missing"; exit 2; }

# ------------------------------------------------------------------ reference vectors
python3 -B "$HERE/p10_rl_ref.py" selftest --bundle "$BUNDLE/records.bundle" > "$OUT/rl_ref_selftest.log" 2>&1 \
  || { cat "$OUT/rl_ref_selftest.log"; echo "p10_record_loader: FAIL reference self-test (log $OUT/rl_ref_selftest.log)"; exit 2; }
tail -1 "$OUT/rl_ref_selftest.log"
python3 -B "$HERE/p10_rl_ref.py" gen --bundle "$BUNDLE/records.bundle" --out "$OUT/vec" \
  --seed ${RL_SEED:-1} --scale ${RL_SCALE:-full} > "$OUT/rl_ref_gen.log" 2>&1 \
  || { cat "$OUT/rl_ref_gen.log"; echo "p10_record_loader: FAIL vector generation (log $OUT/rl_ref_gen.log)"; exit 2; }
cut -c1-300 "$OUT/rl_ref_gen.log"
cp "$OUT/vec/cases_index.txt" "$OUT/cases_index.txt"     # case id -> name/class/reason, kept next to the logs

# ------------------------------------------------------------------ mutant qualification
if (( MUT )); then
  TMO=${RL_TMO:-8192}
  python3 -B "$HERE/p10_rl_ref.py" mutate --rtl "$RTL/eits_p10_record_loader.v" --out "$OUT/mut" || { echo "p10_record_loader_mutants: FAIL mutant generation"; exit 2; }
  typeset -A SIM EXP DSC PHS
  ids=()
  while IFS='|' read -r id sim expect ph desc; do SIM[$id]=$sim; EXP[$id]=$expect; PHS[$id]=$ph; DSC[$id]=$desc; ids+=($id); done < "$OUT/mut/manifest.txt"
  # one self-contained script per mutant; xargs keeps two simulations running at all times
  cat > "$OUT/mut/run_one.sh" <<'EOT'
#!/bin/zsh
# usage: run_one.sh <OUT> <TB file> <TIMEOUT_CYCLES of the timeout run> <mutant id>   (parameters from OUT/mut/manifest.txt)
OUT=$1; TBV=$2; TMO=$3; id=$4
IFS='|' read -r _id sim expect ph desc <<< "$(grep "^$id|" "$OUT/mut/manifest.txt")"
P=(); [[ $sim == timeout ]] && P=(-Ptb_p10_record_loader.TMO=$TMO)
if ! iverilog -g2012 -Wno-timescale -s tb_p10_record_loader $P -o "$OUT/mut/$id.vvp" "$TBV" "$OUT/mut/$id.v" > "$OUT/mut/$id.compile.log" 2>&1; then
  echo "$id|BUILD|$expect|$desc|" > "$OUT/mut/$id.result"; exit 0
fi
( cd "$OUT" && vvp -n "mut/$id.vvp" +VEC="$OUT/vec" +MODE=$sim +PHASES=$ph +STOPFAIL +NO_EARLYLAST > "$OUT/mut/$id.log" 2>&1 ); rc=$?
line=$(grep -E "^TB_P10_RECORD_LOADER: (PASS|FAIL)" "$OUT/mut/$id.log" | tail -1)
if [[ $rc != 0 && $line == *FAIL* ]]; then res=KILLED; elif [[ $rc == 0 && $line == *PASS* ]]; then res=SURVIVED; else res=NOVERDICT; fi
echo "$id|$res|$expect|$desc|$(grep -m1 MISMATCH "$OUT/mut/$id.log" | sed 's/^TB_P10_RECORD_LOADER: MISMATCH //' | cut -c1-90)" > "$OUT/mut/$id.result"
EOT
  ids_run=()
  for id in ${=RL_MUT_IDS:-$ids}; do
    if [[ ${EXP[$id]:-SKIP} == SKIP ]]; then echo "$id|SKIP|-|${DSC[$id]:-not in the manifest}|" > "$OUT/mut/$id.result"; continue; fi
    ids_run+=($id)
  done
  # the long control run (M00) is first, the others fill the second slot
  for id in $ids_run; do print -rN -- "$OUT" "$HERE/tb_p10_record_loader.v" "$TMO" "$id"; done | xargs -0 -n 4 -P ${RL_MUT_JOBS:-2} zsh "$OUT/mut/run_one.sh"
  # report every mutant that has a result (a partial earlier run can be completed with RL_MUT_IDS)
  ids=(); while IFS='|' read -r id _rest; do [[ -f "$OUT/mut/$id.result" ]] && ids+=($id); done < "$OUT/mut/manifest.txt"
  bad=0; kill_ok=0; kill_n=0; surv_ok=0; surv_n=0; skipped=0
  for id in $ids; do
    IFS='|' read -r rid res expect desc first < "$OUT/mut/$id.result"
    if [[ $res == SKIP ]]; then skipped=$(( skipped + 1 )); echo "mutant $id: SKIPPED $desc"; continue; fi
    if [[ $expect == kill ]]; then
      kill_n=$(( kill_n + 1 ))
      if [[ $res == KILLED ]]; then kill_ok=$(( kill_ok + 1 )); echo "mutant $id: killed   ($desc) <- $first"; else bad=$(( bad + 1 )); echo "mutant $id: $res (TB GAP) ($desc)"; fi
    else
      surv_n=$(( surv_n + 1 ))
      if [[ $res == SURVIVED ]]; then surv_ok=$(( surv_ok + 1 )); echo "mutant $id: survived as expected, not mandated by the spec ($desc)"; else bad=$(( bad + 1 )); echo "mutant $id: $res (TB asserts more than the spec) ($desc)"; fi
    fi
  done
  if (( bad == 0 )); then
    echo "p10_record_loader_mutants: PASS (killed $kill_ok/$kill_n, expected survivors $surv_ok/$surv_n, skipped $skipped; logs in $OUT/mut)"; exit 0
  fi
  echo "p10_record_loader_mutants: FAIL ($bad problem(s); killed $kill_ok/$kill_n, survivors $surv_ok/$surv_n; logs in $OUT/mut)"; exit 1
fi

# ------------------------------------------------------------------ compile
TMO=${RL_TMO:-8192}
for v in full timeout; do
  if [[ $v == full ]]; then P=(); else P=(-Ptb_p10_record_loader.TMO=$TMO); fi
  iverilog -g2012 -Wall -Wno-timescale -s tb_p10_record_loader $P -o "$OUT/tb_$v.vvp" \
    "$HERE/tb_p10_record_loader.v" "$RTL/eits_p10_record_loader.v" > "$OUT/compile_$v.log" 2>&1 \
    || { tail -8 "$OUT/compile_$v.log"; echo "p10_record_loader: FAIL compile $v (log $OUT/compile_$v.log)"; exit 2; }
done

# ------------------------------------------------------------------ simulate (2 concurrent processes)
( cd "$OUT" && vvp -n tb_full.vvp +VEC="$OUT/vec" +MODE=full > "$OUT/run_full.log" 2>&1; echo $? > "$OUT/rc_full.txt" ) &
( cd "$OUT" && vvp -n tb_timeout.vvp +VEC="$OUT/vec" +MODE=timeout > "$OUT/run_timeout.log" 2>&1; echo $? > "$OUT/rc_timeout.txt" ) &
wait

rc_all=0
sumc=0
for v in full timeout; do
  rcv=$(cat "$OUT/rc_$v.txt" 2>/dev/null || echo 99)
  line=$(grep -E "^TB_P10_RECORD_LOADER: (PASS|FAIL)" "$OUT/run_$v.log" | tail -1)
  nv=$(grep -cE "^TB_P10_RECORD_LOADER: (PASS|FAIL)" "$OUT/run_$v.log")
  echo "p10_record_loader[$v]: rc=$rcv ${line:-NO_VERDICT}"
  grep -E "^TB_P10_RECORD_LOADER: (INFO|MISMATCH)" "$OUT/run_$v.log" | cut -c1-230 | head -${RL_SHOW:-70}
  if [[ $line == "TB_P10_RECORD_LOADER: PASS checks="* && $rcv == 0 && $nv == 1 ]]; then
    c=${${line#*checks=}%% *}; sumc=$(( sumc + c ))
  else
    rc_all=1
  fi
done
if (( rc_all == 0 )); then
  echo "p10_record_loader: PASS checks=$sumc errors=0 (full+timeout runs; logs in $OUT)"
  exit 0
fi
echo "p10_record_loader: FAIL (see $OUT/run_full.log and $OUT/run_timeout.log; case names in $OUT/vec/cases_index.txt)"
exit 1
