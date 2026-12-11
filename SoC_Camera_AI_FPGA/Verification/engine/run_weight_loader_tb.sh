#!/bin/zsh
# run_weight_loader_tb.sh - run the INDEPENDENT testbench of eits_p10_weight_loader (block WL, VM-14, WP1).
#
# Regenerates the vectors with the package generator + the independent Python reference
# (Verification/oracle/p10_wl_ref.py, which cross-checks itself against gen_p10_program.py, weights_manifest.json
# and the numbers of the contract), builds tb_p10_weight_loader.v with the REAL canonical eits_weight_bank_core on the
# vendor BSRAM model (prim_sim.v) and runs the variants below.  All products go to <OUTDIR> (never into the package).
#
# usage: run_weight_loader_tb.sh [options] <OUTDIR outside the package>
#   --quick               short run of every variant (9-layer sample, fewer random jobs / reset points)
#   --nlayers N           layer sample of the sweeps for the BULK=1 variant (default 70 = all)
#   --seed S              seed of the random profiles (default 1)
#   --variants LIST       comma list of: bulk (BULK=1, Spec base), legacy (BULK=0, LEGACY32 8-word serialiser),
#                         base (BULK=1, weight stage at an alternative 4 KiB aligned base)   default: bulk,legacy,base
#   --dut-src FILE        DUT source (default src/rtl_p10/eits_p10_weight_loader.v)
#   --dut-module NAME     DUT module name (default eits_p10_weight_loader)
#   --reference           shortcut: the contract-derived reference DUT of the DV engineer (control run)
#   --plusarg A           extra plusarg for every run (repeatable), e.g. --plusarg +STOPFAIL
#   --no-gen              reuse <OUTDIR>/vec from a previous run
#   --mutants             additionally run the mutation test of the testbench (p10_wl_mutants.sh, ~60 planted bugs in the
#                         contract-derived reference DUT; every mutant must be killed) - independent of --dut-src
# Last stdout line = the verdict 'TB_P10_WEIGHT_LOADER: PASS checks=N errors=0' / 'TB_P10_WEIGHT_LOADER: FAIL ...'.
# Exit status: 0 PASS, 1 FAIL (testbench or reference), 2 usage, 3 BLOCKED (tool or vendor model SHA mismatch),
#              4 compile error, 5 no verdict.
set -u
HERE=${0:a:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PRIM=${PRIM:-$GOWIN/simlib/gw5a/prim_sim.v}
PINS=${EITS_PINS:-$ROOT/Verification/pins}

QUICK=0; NL=70; SEED=1; VARIANTS=bulk,legacy,base; GEN=1; MUTANTS=0
DUT_SRC="$ROOT/src/rtl_p10/eits_p10_weight_loader.v"; DUT_MOD=eits_p10_weight_loader
EXTRA=(); OUT=""
while (( $# )); do
  case $1 in
    --quick) QUICK=1; shift;;
    --nlayers) NL=$2; shift 2;;
    --seed) SEED=$2; shift 2;;
    --variants) VARIANTS=$2; shift 2;;
    --dut-src) DUT_SRC=$2; shift 2;;
    --dut-module) DUT_MOD=$2; shift 2;;
    --reference) DUT_SRC="$ROOT/Verification/engine/p10_wl_ref_dut.v"; DUT_MOD=p10_wl_ref_dut; shift;;
    --plusarg) EXTRA+=($2); shift 2;;
    --no-gen) GEN=0; shift;;
    --mutants) MUTANTS=1; shift;;
    -*) print -u2 "unknown option $1 (see the header of $0)"; exit 2;;
    *) OUT=$1; shift;;
  esac
done
[[ -n $OUT ]] || { print -u2 "usage: $0 [options] <OUTDIR>"; exit 2; }
mkdir -p "$OUT" || exit 2
OUT=${OUT:A}
case $OUT in ${ROOT:A}/*|${ROOT:A}) print -u2 "OUTDIR must be outside the package ($ROOT)"; exit 2;; esac

for t in iverilog vvp python3 shasum; do
  (( $+commands[$t] )) || { echo "BLOCKED: $t not found in PATH"; echo "TB_P10_WEIGHT_LOADER: BLOCKED (missing $t)"; exit 3; }
done
[[ -r $PRIM ]] || { echo "BLOCKED: vendor BSRAM model $PRIM missing"; echo "TB_P10_WEIGHT_LOADER: BLOCKED (vendor model)"; exit 3; }
if [[ -r $PINS/prim_sim.sha256 ]]; then
  got=$(shasum -a 256 "$PRIM" | cut -c1-64); want=$(cut -c1-64 "$PINS/prim_sim.sha256")
  [[ $got == $want ]] || { echo "BLOCKED: vendor model SHA-256 mismatch (got $got, pinned $want)"; echo "TB_P10_WEIGHT_LOADER: BLOCKED (vendor model SHA)"; exit 3; }
fi
for f in "$DUT_SRC" "$ROOT/src/rtl_canonical/eits_weight_bank.v" "$ROOT/src/rtl_canonical/eits_weight_bank_core_guarded.v" \
         "$HERE/tb_p10_weight_loader.v" "$HERE/p10_wl_ddr_model.v" "$ROOT/Verification/oracle/p10_wl_ref.py"; do
  [[ -r $f ]] || { echo "BLOCKED: $f missing"; echo "TB_P10_WEIGHT_LOADER: BLOCKED (missing file)"; exit 3; }
done

CMDS="$OUT/commands.txt"; : > $CMDS
say() { print -r -- "$*" | tee -a $CMDS; }

# ---------------------------------------------------------------- vectors
if (( GEN )); then
  rm -rf "$OUT/prog" "$OUT/vec"; mkdir -p "$OUT/prog"
  c1=(python3 -B "$ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py" --repo-root "$ROOT" --out "$OUT/prog/program.bundle"
      --map "$OUT/prog/program.map.json" --hex-dir "$OUT/prog/hex")
  say "CMD: ${c1[*]}"
  "${c1[@]}" > "$OUT/gen_program.log" 2>&1 || { echo "package generator FAILED (see $OUT/gen_program.log)"; tail -3 "$OUT/gen_program.log"
    echo "TB_P10_WEIGHT_LOADER: FAIL (vector generation)"; exit 1; }
  c2=(python3 -B "$ROOT/Verification/oracle/p10_wl_ref.py" --repo-root "$ROOT" --out "$OUT" --gen-dir "$OUT/prog")
  say "CMD: ${c2[*]}"
  "${c2[@]}" > "$OUT/ref.log" 2>&1; rc=$?
  tail -4 "$OUT/ref.log" | tee -a $CMDS
  (( rc == 0 )) || { echo "independent reference FAILED its own cross-checks (see $OUT/ref.log)"; echo "TB_P10_WEIGHT_LOADER: FAIL (reference cross-check)"; exit 1; }
fi
[[ -r $OUT/vec/wli_meta.hex ]] || { echo "no vectors in $OUT/vec"; echo "TB_P10_WEIGHT_LOADER: FAIL (no vectors)"; exit 1; }

# ---------------------------------------------------------------- file list (private to this runner)
FL="$OUT/wl_tb.f"
{
  print -r -- "$HERE/tb_p10_weight_loader.v"
  print -r -- "$HERE/p10_wl_ddr_model.v"
  print -r -- "$DUT_SRC"
  print -r -- "$ROOT/src/rtl_canonical/eits_weight_bank.v"
  print -r -- "$ROOT/src/rtl_canonical/eits_weight_bank_core_guarded.v"
  print -r -- "$PRIM"
} > $FL

# ---------------------------------------------------------------- variants
total_checks=0; total_err=0; nfail=0; summary=()
for v in ${(s:,:)VARIANTS}; do
  case $v in
    bulk)   B=1; WS="32'h10200000"; PA=(+NLAYERS=$NL);;
    legacy) B=0; WS="32'h10200000"; PA=(+NLAYERS=$(( QUICK ? 9 : 14 )));;
    base)   B=1; WS="32'h2A315000"; PA=(+NLAYERS=$(( QUICK ? 9 : 14 )) +PHASES=19);;
    *) print -u2 "unknown variant $v"; exit 2;;
  esac
  (( QUICK )) && PA+=(+QUICK)
  vvpf="$OUT/tb_$v.vvp"
  cc=(iverilog -g2012 -Wall -Wno-timescale -DDUT_MODULE=$DUT_MOD -P tb_p10_weight_loader.BULK=$B
      -P tb_p10_weight_loader.WSTAGE=$WS -s tb_p10_weight_loader -o $vvpf -f $FL)
  say "CMD: ${cc[*]}"
  "${cc[@]}" > "$OUT/compile_$v.log" 2>&1 || { echo "COMPILE ERROR ($v), see $OUT/compile_$v.log"; grep -v 'prim_sim.v' "$OUT/compile_$v.log" | head -8
     echo "TB_P10_WEIGHT_LOADER: FAIL (compile error, variant $v)"; exit 4; }
  grep -v 'prim_sim.v' "$OUT/compile_$v.log" | grep -i 'warning\|error' | head -5
  rr=(vvp -n $vvpf +VECDIR=$OUT/vec +SEED=$SEED $PA $EXTRA)
  say "CMD: (cd $OUT && ${rr[*]})"
  ( cd $OUT && "${rr[@]}" ) > "$OUT/run_$v.log" 2>&1
  rc=$?
  line=$(grep -E '^TB_P10_WEIGHT_LOADER: (PASS|FAIL)' "$OUT/run_$v.log" | tail -1)
  grep -E '^(WL-COV|WL-INFO|WL-LAT|TB: (timeout|bank-wait|RELEASE done|illegal job|bank reply with wrong op))' "$OUT/run_$v.log" | sed "s/^/[$v] /"
  if [[ -z $line ]]; then
    echo "[$v] NO VERDICT (vvp rc=$rc, see $OUT/run_$v.log)"; tail -5 "$OUT/run_$v.log"; (( nfail++ )); summary+=("$v: NO-VERDICT"); continue
  fi
  n=${${line#*checks=}%% *}; e=${line##*errors=}
  total_checks=$(( total_checks + n ))
  if [[ $line == *PASS* && $rc -eq 0 ]]; then summary+=("$v: PASS checks=$n"); echo "[$v] $line"
  else
    (( nfail++ )); total_err=$(( total_err + ${e:-1} )); summary+=("$v: FAIL checks=$n errors=$e (rc=$rc)")
    echo "[$v] $line"; grep -E '^TB: ERROR' "$OUT/run_$v.log" | head -12
  fi
done
echo "WL-SUMMARY: ${(j:; :)summary}"
if (( MUTANTS )); then
  mc=(zsh "$HERE/p10_wl_mutants.sh" "$OUT/mutants")
  say "CMD: ${mc[*]}"
  mkdir -p "$OUT/mutants"; cp -r "$OUT/vec" "$OUT/mutants/" 2>/dev/null
  "${mc[@]}" > "$OUT/mutants.log" 2>&1; mrc=$?
  grep -E '^(MUT .*(SURVIVED|COMPILE-ERROR|control FAILED)|WL-MUTANTS)' "$OUT/mutants.log"
  (( mrc == 0 )) || { (( nfail++ )); summary+=("mutants: SURVIVORS (see $OUT/mutants.log)"); }
fi
if (( nfail == 0 )); then
  echo "TB_P10_WEIGHT_LOADER: PASS checks=$total_checks errors=0"; exit 0
else
  echo "TB_P10_WEIGHT_LOADER: FAIL checks=$total_checks errors=$total_err"; exit 1
fi
