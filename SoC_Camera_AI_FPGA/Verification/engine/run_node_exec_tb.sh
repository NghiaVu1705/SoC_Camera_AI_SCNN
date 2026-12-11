#!/bin/zsh
# run_node_exec_tb.sh - run the INDEPENDENT testbench of eits_p10_node_exec (block NX, VM-16, work package WP5).
#
# Regenerates the vectors with the package tools into <OUTDIR> (program bundle: gen_p10_program.py; record bundle + command
# vectors with --check --check-identity-overlay: gen_p10_records.py; the independent reference Verification/oracle/p10_nx_ref.py
# derives the expected values from the two bundles and cross-checks them against the package patch, the layer programs,
# program.map.json, params_g12.bin and the golden tensor sizes), builds tb_p10_node_exec.v with the behavioural stubs
# p10_nx_stub_*.v (iverilog -g2012 -Wall -Wno-timescale, file lists private to this runner) and runs the scenarios.
# Nothing is written into the package.
#
# usage: run_node_exec_tb.sh [options] <OUTDIR outside the package>
#   --quick              reduced fault / reset sweeps (the complete program of all four models still runs)
#   --scen LIST          comma list of: smoke timing handshake prefetch dispatch record edge8 progress faults resets stress
#                        slowinit full (default: all); evidence scenarios on request: obscmd errprobe faultmini coarse13
#   --jobs N             1 = one simulation, 2 = two simulations in parallel (default 2; the scenarios are split in two groups)
#   --seed S             seed of the testbench $urandom (default 1)
#   --dut-src FILE       DUT source (default src/rtl_p10/eits_p10_node_exec.v)
#   --dut-module NAME    DUT module name (default eits_p10_node_exec)
#   --no-gen             reuse <OUTDIR>/gen and <OUTDIR>/vec of a previous run
#   --no-check           run the record generator without --check / --check-identity-overlay (faster, not for sign-off)
#   --plusarg A          extra plusarg for every simulation (repeatable), e.g. --plusarg +VERBOSE
#   --mutants            additionally run the port-level mutation campaign of the testbench (p10_nx_mutants.sh, every
#                        mutant of the DUT wrapper must be killed); independent of --dut-src
# Last stdout line = the verdict  TB_P10_NODE_EXEC: PASS checks=N errors=0  /  TB_P10_NODE_EXEC: FAIL ...
# Exit status: 0 PASS, 1 FAIL, 2 usage, 3 BLOCKED (tool missing), 4 compile error, 5 no verdict.
set -u
HERE=${0:a:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}

QUICK=0; JOBS=2; SEED=1; GEN=1; CHECK=1; MUT=0; SCEN=all
DUT_SRC="$ROOT/src/rtl_p10/eits_p10_node_exec.v"; DUT_MOD=eits_p10_node_exec
EXTRA=(); OUT=""
while (( $# )); do
  case $1 in
    --quick) QUICK=1; shift;;
    --scen) SCEN=$2; shift 2;;
    --jobs) JOBS=$2; shift 2;;
    --seed) SEED=$2; shift 2;;
    --dut-src) DUT_SRC=$2; shift 2;;
    --dut-module) DUT_MOD=$2; shift 2;;
    --no-gen) GEN=0; shift;;
    --no-check) CHECK=0; shift;;
    --plusarg) EXTRA+=($2); shift 2;;
    --mutants) MUT=1; shift;;
    -*) print -u2 "unknown option $1 (see the header of $0)"; exit 2;;
    *) OUT=$1; shift;;
  esac
done
[[ -n $OUT ]] || { print -u2 "usage: $0 [options] <OUTDIR>"; exit 2; }
mkdir -p "$OUT" || exit 2
OUT=${OUT:A}
case $OUT in ${ROOT:A}/*|${ROOT:A}) print -u2 "OUTDIR must be outside the package ($ROOT)"; exit 2;; esac

for t in iverilog vvp python3; do
  (( $+commands[$t] )) || { echo "BLOCKED: $t not found in PATH"; echo "TB_P10_NODE_EXEC: BLOCKED (missing $t)"; exit 3; }
done
for f in "$DUT_SRC" "$HERE/tb_p10_node_exec.v" "$HERE/p10_nx_stub_rl.v" "$HERE/p10_nx_stub_wl.v" "$HERE/p10_nx_stub_sl.v" \
         "$HERE/p10_nx_stub_tw.v" "$HERE/p10_nx_stub_os.v" "$HERE/p10_nx_stub_par.v" "$HERE/p10_nx_stub_nc.v" \
         "$ROOT/Verification/oracle/p10_nx_ref.py" "$ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py" \
         "$ROOT/src/rtl_p10/tools/gen_p10_records.py"; do
  [[ -r $f ]] || { echo "BLOCKED: $f missing"; echo "TB_P10_NODE_EXEC: BLOCKED (missing file)"; exit 3; }
done

CMDS="$OUT/commands.txt"; : > $CMDS
say() { print -r -- "$*" | tee -a $CMDS; }

# ---------------------------------------------------------------- vectors
if (( GEN )); then
  rm -rf "$OUT/gen" "$OUT/vec"; mkdir -p "$OUT/gen/hex"
  c1=(python3 -B "$ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py" --repo-root "$ROOT" --out "$OUT/gen/program.bundle"
      --map "$OUT/gen/program.map.json" --hex-dir "$OUT/gen/hex")
  say "CMD: ${c1[*]}"
  "${c1[@]}" > "$OUT/gen_program.log" 2>&1 || { echo "program generator FAILED (see $OUT/gen_program.log)"; tail -3 "$OUT/gen_program.log"
    echo "TB_P10_NODE_EXEC: FAIL (vector generation)"; exit 1; }
  c2=(python3 -B "$ROOT/src/rtl_p10/tools/gen_p10_records.py" --repo-root "$ROOT" --program-bundle "$OUT/gen/program.bundle"
      --out "$OUT/gen/records.bundle" --map "$OUT/gen/records.map.json" --hex-dir "$OUT/gen/hex" --commands-hex "$OUT/gen/hex")
  (( CHECK )) && c2+=(--check --check-identity-overlay)
  say "CMD: ${c2[*]}"
  "${c2[@]}" > "$OUT/gen_records.log" 2>&1 || { echo "record generator FAILED (see $OUT/gen_records.log)"; tail -3 "$OUT/gen_records.log"
    echo "TB_P10_NODE_EXEC: FAIL (vector generation)"; exit 1; }
  c3=(python3 -B "$ROOT/Verification/oracle/p10_nx_ref.py" --repo-root "$ROOT" --gen-dir "$OUT/gen" --out "$OUT" --selftest)
  say "CMD: ${c3[*]}"
  "${c3[@]}" > "$OUT/ref.log" 2>&1; rc=$?
  grep -E '^NXREF: (PASS|FAIL|golden|package|vectors|selftest)' "$OUT/ref.log" | tee -a $CMDS
  (( rc == 0 )) || { echo "independent reference FAILED its own cross-checks (see $OUT/ref.log)"; echo "TB_P10_NODE_EXEC: FAIL (reference cross-check)"; exit 1; }
fi
for f in nx_layout.vh nodes.hex nodex.hex cmds.hex cmdx.hex units.hex models.hex rec_cmd.hex rec_desc.hex rec_frame.hex rec_meta.hex; do
  [[ -r $OUT/vec/$f ]] || { echo "no vector $OUT/vec/$f"; echo "TB_P10_NODE_EXEC: FAIL (no vectors)"; exit 1; }
done
[[ -r $OUT/gen/hex/stage.hex256 ]] || { echo "no $OUT/gen/hex/stage.hex256"; echo "TB_P10_NODE_EXEC: FAIL (no weight stage image)"; exit 1; }

# ---------------------------------------------------------------- file list (private to this runner) and build
FL="$OUT/nx_tb.f"
{
  print -r -- "$HERE/tb_p10_node_exec.v"
  for s in rl wl sl tw os par nc; do print -r -- "$HERE/p10_nx_stub_$s.v"; done
  print -r -- "$DUT_SRC"
} > $FL
VVP="$OUT/tb_nx.vvp"
cc=(iverilog -g2012 -Wall -Wno-timescale -I "$OUT/vec" -DNX_DUT=$DUT_MOD -s tb_p10_node_exec -o $VVP -f $FL)
say "CMD: ${cc[*]}"
"${cc[@]}" > "$OUT/compile.log" 2>&1 || { echo "COMPILE ERROR, see $OUT/compile.log"; head -12 "$OUT/compile.log"
   echo "TB_P10_NODE_EXEC: FAIL (compile error)"; exit 4; }
grep -i 'warning' "$OUT/compile.log" | head -5

# ---------------------------------------------------------------- scenario groups
typeset -a ALL XTRA; ALL=(smoke timing handshake prefetch dispatch record edge8 progress faults resets stress slowinit full)
XTRA=(obscmd errprobe faultmini coarse13)   # evidence / helper scenarios, only on request
typeset -a SEL
if [[ $SCEN == all ]]; then SEL=($ALL); else SEL=(${(s:,:)SCEN}); fi
for s in $SEL; do (( ${ALL[(Ie)$s]} || ${XTRA[(Ie)$s]} )) || { print -u2 "unknown scenario $s"; exit 2; }; done
typeset -a G1 G2
if (( JOBS >= 2 && ${#SEL} > 1 )); then
  for s in $SEL; do
    case $s in full|resets|record|dispatch|edge8|smoke) G1+=($s);; *) G2+=($s);; esac
  done
else
  G1=($SEL)
fi
typeset -a PA
mkpa() {   # mkpa <scenarios...>: PA = plusargs of one simulation
  PA=(+VECDIR=$OUT/vec +HEXDIR=$OUT/gen/hex +SEED=$SEED)
  (( QUICK )) && PA+=(+QUICK)
  local s; for s in "$@"; do PA+=(+SCEN_$s); done
  PA+=($EXTRA)
}
run_group() {  # run_group <tag> <scenarios...>
  local tag=$1; shift
  mkpa "$@"
  ( cd $OUT && vvp -n $VVP $PA ) > "$OUT/run_$tag.log" 2>&1
  print $? > "$OUT/run_$tag.rc"
}
say "GROUP 1: ${G1[*]}"; say "GROUP 2: ${G2[*]:-(none)}"
mkpa $G1; say "CMD: (cd $OUT && vvp -n $VVP ${PA[*]})"
if (( ${#G2} )); then mkpa $G2; say "CMD: (cd $OUT && vvp -n $VVP ${PA[*]})"; fi
rm -f $OUT/run_g1.rc $OUT/run_g2.rc
run_group g1 $G1 &
pid1=$!
if (( ${#G2} )); then run_group g2 $G2 & pid2=$!; else pid2=""; fi
wait $pid1; [[ -n $pid2 ]] && wait $pid2

total_checks=0; total_err=0; nfail=0; summary=()
for tag in g1 g2; do
  [[ -r $OUT/run_$tag.log ]] || continue
  line=$(grep -E '^TB_P10_NODE_EXEC: (PASS|FAIL)' "$OUT/run_$tag.log" | tail -1)
  rc=$(cat $OUT/run_$tag.rc 2>/dev/null || echo 99)
  grep -E '^TB: (--- scenario|scenario |COVERAGE|TIMING|OBSERVATION)' "$OUT/run_$tag.log" | sed "s/^/[$tag] /"
  if [[ -z $line ]]; then
    echo "[$tag] NO VERDICT (vvp rc=$rc, see $OUT/run_$tag.log)"; tail -5 "$OUT/run_$tag.log"; (( nfail++ )); summary+=("$tag: NO-VERDICT"); continue
  fi
  n=${${line#*checks=}%% *}; e=${line##*errors=}; e=${e%% *}
  total_checks=$(( total_checks + n ))
  if [[ $line == *PASS* && $rc -eq 0 ]]; then summary+=("$tag: PASS checks=$n"); echo "[$tag] $line"
  else
    (( nfail++ )); total_err=$(( total_err + ${e:-1} )); summary+=("$tag: FAIL checks=$n errors=$e (rc=$rc)")
    echo "[$tag] $line"; grep -E '^TB: (ERROR|HANG)' "$OUT/run_$tag.log" | cut -c1-240 | head -20
  fi
done
echo "NX-SUMMARY: ${(j:; :)summary}"
if (( MUT )); then
  mc=(zsh "$HERE/p10_nx_mutants.sh" "$OUT/mutants")
  say "CMD: ${mc[*]}"
  mkdir -p "$OUT/mutants"
  "${mc[@]}" > "$OUT/mutants.log" 2>&1; mrc=$?
  grep -E '^(MUT |NX-MUTANTS)' "$OUT/mutants.log" | tail -80
  (( mrc == 0 )) || { (( nfail++ )); summary+=("mutants: SURVIVORS (see $OUT/mutants.log)"); }
fi
if (( nfail == 0 )); then
  echo "TB_P10_NODE_EXEC: PASS checks=$total_checks errors=0"; exit 0
else
  echo "TB_P10_NODE_EXEC: FAIL checks=$total_checks errors=$total_err"; exit 1
fi
