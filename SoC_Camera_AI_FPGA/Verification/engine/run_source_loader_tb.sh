#!/bin/zsh
# run_source_loader_tb.sh - run the INDEPENDENT testbench of eits_p10_source_loader (block SL, RTL Plan P12-04,
# Verification Plan VM-15, work package WP2, contract S3.2 / S8).
#
# What it does (all products go to <OUTDIR>, never into the package):
#   1. regenerates program.bundle with the package generator (gen_p10_program.py) and the vectors with the independent
#      Python reference Verification/oracle/p10_sl_ref.py, after its own cross-checks C1..C5 (decoded program == layer
#      programs, 2,296 loads / 3,939 commands, patch geometry == proof records of gen_p10_records for every command,
#      pool image == gen_case.Layer.src_image of the 24 audit cases, contract numbers: straddle statistics, pool sizes);
#   2. builds tb_p10_source_loader.v with the REAL canonical eits_source_hub + eits_source_pool on the vendor BSRAM model
#      (variant h1) or with the hub acceptance-rule model (variant h0, ~50x faster; the model is cross-checked against the
#      real hub in every h1 run), plus build variants SLOTS=8 (s8), MAXW=17 (w17), INIT_SWEEP=0 (ns);
#   3. runs the simulation matrix (at most 2 simulations at a time) and the canonical-flow integration (T2: 21 cases);
#   4. optional: --mutants  mutation test of the testbench itself (port-level mutants of the DUT outputs and 33 planted
#      bugs in the contract-derived reference DUT p10_sl_ref_dut.v); every mutant must be killed;
#      --reference  runs the matrix against the reference DUT instead of the author RTL (control run of the testbench).
#
# usage: run_source_loader_tb.sh [options] <OUTDIR outside the package>
#   --quick            reduced matrix (strides x ~10; for a smoke run, not for sign-off)
#   --seed S           seed of the random profiles (default 1)
#   --jobs N           parallel simulations (default 2, maximum 2)
#   --only LIST        comma list of run names (see the table printed by --list)
#   --list             print the run table and exit
#   --no-flow          skip the canonical-flow integration runs
#   --no-gen           reuse <OUTDIR>/vec and <OUTDIR>/prog of a previous run
#   --reference        DUT = Verification/engine/p10_sl_ref_dut.v (control run)
#   --mutants          also run the mutation test of the testbench (independent of --dut-src)
#   --dut-src FILE     DUT source (repeatable; default the two author files src/rtl_p10/eits_p10_source_loader{,_slot}.v)
#   --dut-module NAME  DUT module name (default eits_p10_source_loader)
# Last stdout line = the verdict 'TB_P10_SOURCE_LOADER: PASS checks=N errors=0' / 'TB_P10_SOURCE_LOADER: FAIL checks=N errors=M'.
# Exit status: 0 PASS, 1 FAIL, 2 usage, 3 BLOCKED (tool or vendor model), 4 compile error, 5 no verdict.
#
# Coverage map (contract S3.2 test plan T1..T7, S8 acceptance):
#   T1  real / real_hub / dir* / rand*: image set equality (zero words, no duplicates, CE inside the pool), 2,296 real loads,
#       request stream S3.2.1, BSRAM content of the real hub (h1 runs)
#   T2  flow_*: canonical-flow integration, conv output bit-exact vs the plain-conv oracle, pool image == gen_case.src_image
#   T3  every run: flag order, activation in one cycle, generation, ce/valid rule, distinct units, per-lane in-order words,
#       job-boundary rule, hub acceptance, dones in order/held, sl_busy, progress pulses
#   T4  lat*, stress_*: DDR latency 4/8/12 engine cycles (= UI 0/8/16), jitter 0..24, request stalls, return gaps, pops
#       delayed, presentation gaps, compute delays
#   T5  real_serial (T_load per class <= slot-model maximum + 5 %, STEM_RGB <= 312 hard), real_pipe (commit interval)
#   T6  t6: busy pool waits, activation <= 2 cycles after the free pulse, in-order completion, depth 2, same-pool misuse 0x0B
#   T7  sweep (+ nosweep): 2 x 1024 beats x 32 units, flags, hub accepts every beat, BSRAM zero, resets at several points
#   faults  safe / safe17 / flt (0x02: contract limits and safe-fail class), fault (0x07 error, 0x07 timeout, 0x09, first cause
#       wins, sticky, recovery by reset), reset (resets at random points of the lifetime of jobs)
# Not covered (and why): the free_q power-up value (contract silent), the node_exec-side request timing, the Yosys area and
#   Verilator -Wall of the DUT (author deliverables), timing closure, the DENSE_S1 patches with in_w, wp or ox not a multiple of
#   8 (the contract formula has no byte pitch there: only the safe-fail check "exact image or fault 0x02" is made).
set -u
HERE=${0:a:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PRIM=${PRIM:-$GOWIN/simlib/gw5a/prim_sim.v}
PINS=${EITS_PINS:-$ROOT/Verification/pins}
CANON=$ROOT/src/rtl_canonical

QUICK=0; SEED=1; JOBS=2; ONLY=""; LIST=0; NOFLOW=0; GEN=1; REF=0; MUTANTS=0
DUT_SRC=(); DUT_MOD=eits_p10_source_loader; OUT=""
while (( $# )); do
  case $1 in
    --quick) QUICK=1; shift;;
    --seed) SEED=$2; shift 2;;
    --jobs) JOBS=$2; shift 2;;
    --only) ONLY=$2; shift 2;;
    --list) LIST=1; shift;;
    --no-flow) NOFLOW=1; shift;;
    --no-gen) GEN=0; shift;;
    --reference) REF=1; shift;;
    --mutants) MUTANTS=1; shift;;
    --dut-src) DUT_SRC+=($2); shift 2;;
    --dut-module) DUT_MOD=$2; shift 2;;
    -*) print -u2 "unknown option $1 (see the header of $0)"; exit 2;;
    *) OUT=$1; shift;;
  esac
done
(( JOBS > 2 )) && JOBS=2
(( JOBS < 1 )) && JOBS=1
(( ${#DUT_SRC} )) || DUT_SRC=("$ROOT/src/rtl_p10/eits_p10_source_loader.v" "$ROOT/src/rtl_p10/eits_p10_source_loader_slot.v")
if (( REF )); then DUT_SRC=("$HERE/p10_sl_ref_dut.v"); DUT_MOD=p10_sl_ref_dut; fi

# ------------------------------------------------------------------------------------------------ run table
typeset -a RUNS
add_run() { RUNS+=("$1|$2|$3"); }       # name|variant|plusargs
if (( QUICK )); then S1=12; SH=97; SL=61; NR=6; SD=4; else S1=1; SH=24; SL=11; NR=24; SD=1; fi
add_run sweep       h1 "+PHASE=sweep"
add_run t6          h1 "+PHASE=t6"
add_run fault       h0 "+PHASE=fault"
add_run reset       h0 "+PHASE=reset +NRESET=$NR"
add_run real_serial h0 "+PHASE=real +PIPE=0 +T5=1 +STRIDE=$S1"
add_run real_pipe   h0 "+PHASE=real +PIPE=1 +T5=1 +STRIDE=$S1"
add_run real_hub    h1 "+PHASE=real +PIPE=1 +STRIDE=$SH +OFFSET=5"
if (( QUICK )); then add_run dir h0 "+PHASE=dirA +STRIDE=2"; else add_run dir h0 "+PHASE=dir"; fi
add_run dir_hub     h1 "+PHASE=dirA +STRIDE=$(( 3 * SD ))"
add_run rand        h0 "+PHASE=rand +STRIDE=$SD +SEED=$SEED"
add_run rand_hub    h1 "+PHASE=rand +STRIDE=$(( 9 * SD )) +SEED=$SEED"
add_run safe        h0 "+PHASE=safe"
add_run flt         h0 "+PHASE=flt"
add_run lat4        h0 "+PHASE=real +STRIDE=$SL +LAT=4"
add_run lat8        h0 "+PHASE=real +STRIDE=$SL +OFFSET=1 +LAT=8"
add_run lat12       h0 "+PHASE=real +STRIDE=$SL +OFFSET=2 +LAT=12"
add_run stress_real h0 "+PHASE=real +STRIDE=$(( 7 * SD )) +OFFSET=2 +LAT=12 +JIT=24 +RQSTALL=30 +GAP=30 +DONEDLY=50 +IGAP=6 +COMP=40 +SEED=$SEED"
add_run stress_rand h0 "+PHASE=rand +STRIDE=$SD +LAT=4 +JIT=24 +RQSTALL=50 +GAP=50 +DONEDLY=70 +IGAP=10 +SEED=$(( SEED + 6 ))"
add_run dir_s8      s8 "+PHASE=dirA +STRIDE=$SD"
add_run real_s8     s8 "+PHASE=real +STRIDE=$(( 8 * SD ))"
add_run real_w17    w17 "+PHASE=real +STRIDE=$(( 10 * SD ))"
add_run safe_w17    w17 "+PHASE=safe17"
add_run nosweep     ns "+PHASE=sweep"
add_run dir_ns      ns "+PHASE=dirA +STRIDE=$(( 3 * SD ))"

if (( LIST )); then
  for r in $RUNS; do print -r -- ${r//|/  }; done
  print "flow_<case>  fl  (21 cases of p10_sl_flow_gen.py --list, canonical-flow integration)"
  exit 0
fi
[[ -n $OUT ]] || { print -u2 "usage: $0 [options] <OUTDIR>   (see the header)"; exit 2; }
mkdir -p "$OUT" || exit 2
OUT=${OUT:A}
case $OUT in ${ROOT:A}/*|${ROOT:A}|${${ROOT:A}:h}/*) print -u2 "OUTDIR must be outside the package ($ROOT)"; exit 2;; esac

for t in iverilog vvp python3 shasum; do
  (( $+commands[$t] )) || { echo "BLOCKED: $t not found in PATH"; echo "TB_P10_SOURCE_LOADER: BLOCKED (missing $t)"; exit 3; }
done
[[ -r $PRIM ]] || { echo "BLOCKED: vendor BSRAM model $PRIM missing"; echo "TB_P10_SOURCE_LOADER: BLOCKED (vendor model)"; exit 3; }
if [[ -r $PINS/prim_sim.sha256 ]]; then
  got=$(shasum -a 256 "$PRIM" | cut -c1-64); want=$(cut -c1-64 "$PINS/prim_sim.sha256")
  [[ $got == $want ]] || { echo "BLOCKED: vendor model SHA-256 mismatch (got $got, pinned $want)"; echo "TB_P10_SOURCE_LOADER: BLOCKED (vendor model SHA)"; exit 3; }
fi
CF=(eits_source_hub eits_source_pool eits_source_vector_reader eits_stem_row_formatter eits_dw_row_formatter eits_ocr_chunk_formatter)
for f in $DUT_SRC $HERE/tb_p10_source_loader.v $HERE/tb_p10_source_loader_flow.v $HERE/p10_sl_ddr_model.v \
         $ROOT/Verification/oracle/p10_sl_ref.py $ROOT/Verification/oracle/p10_sl_flow_gen.py \
         $ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py; do
  [[ -r $f ]] || { echo "BLOCKED: $f missing"; echo "TB_P10_SOURCE_LOADER: BLOCKED (missing file)"; exit 3; }
done
for m in $CF; do [[ -r $CANON/$m.v ]] || { echo "BLOCKED: $CANON/$m.v missing"; echo "TB_P10_SOURCE_LOADER: BLOCKED (canonical RTL)"; exit 3; }; done

CMDS="$OUT/commands.txt"; : > $CMDS
say() { print -r -- "$*" | tee -a $CMDS; }
sel() { [[ -z $ONLY ]] || [[ ,$ONLY, == *,$1,* ]]; }

# ------------------------------------------------------------------------------------------------ vectors
if (( GEN )); then
  rm -rf "$OUT/prog" "$OUT/vec" "$OUT/flow"; mkdir -p "$OUT/prog/hex" "$OUT/flow"
  c1=(python3 -B "$ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py" --repo-root "$ROOT" --out "$OUT/prog/program.bundle"
      --map "$OUT/prog/program.map.json" --hex-dir "$OUT/prog/hex")
  say "CMD: ${c1[*]}"
  "${c1[@]}" > "$OUT/gen_program.log" 2>&1 || { echo "package generator FAILED (see $OUT/gen_program.log)"; tail -3 "$OUT/gen_program.log"
    echo "TB_P10_SOURCE_LOADER: FAIL (vector generation)"; exit 1; }
  c2=(python3 -B "$ROOT/Verification/oracle/p10_sl_ref.py" --repo-root "$ROOT" --bundle "$OUT/prog/program.bundle" --selftest --gen --out "$OUT" --seed $SEED)
  say "CMD: ${c2[*]}"
  "${c2[@]}" > "$OUT/ref.log" 2>&1; rc=$?
  grep -E '^(C[1-5]|suite|P10-SL-REF)' "$OUT/ref.log" | cut -c1-230 | tee -a $CMDS
  (( rc == 0 )) || { echo "independent reference FAILED its own cross-checks (see $OUT/ref.log)"; echo "TB_P10_SOURCE_LOADER: FAIL (reference cross-check)"; exit 1; }
fi
[[ -r $OUT/vec/real_meta.hex ]] || { echo "no vectors in $OUT/vec"; echo "TB_P10_SOURCE_LOADER: FAIL (no vectors)"; exit 1; }

# ------------------------------------------------------------------------------------------------ builds
mkfl() {   # mkfl <file> : file list of the module testbench
  { print -r -- "$HERE/tb_p10_source_loader.v"; print -r -- "$HERE/p10_sl_ddr_model.v"
    for f in $DUT_SRC; do print -r -- "$f"; done
    for m in $CF; do print -r -- "$CANON/$m.v"; done
    print -r -- "$PRIM"; } > $1
}
FL="$OUT/sl_tb.f"; mkfl $FL
build() {  # build <variant> <hubreal> <iverilog -P/-D args...>
  local v=$1 h=$2; shift 2
  local cc=(iverilog -g2012 -Wall -Wno-timescale -DDUT_MODULE=$DUT_MOD -P tb_p10_source_loader.HUBREAL=$h "$@" -s tb_p10_source_loader -o "$OUT/tb_$v.vvp" -f $FL)
  say "CMD: ${cc[*]}"
  "${cc[@]}" > "$OUT/compile_$v.log" 2>&1 || { echo "COMPILE ERROR ($v), see $OUT/compile_$v.log"
    grep -v 'prim_sim.v' "$OUT/compile_$v.log" | head -8; echo "TB_P10_SOURCE_LOADER: FAIL (compile error, variant $v)"; exit 4; }
  grep -v 'prim_sim.v' "$OUT/compile_$v.log" | grep -v 'rtl_canonical' | grep -i 'warning\|error' | head -5
}
need() { local v; for r in $RUNS; do v=${${(s:|:)r}[2]}; [[ $v == $1 ]] && sel ${r%%|*} && return 0; done; return 1; }
need h1  && build h1 1
need h0  && build h0 0
need s8  && build s8 0 -P tb_p10_source_loader.SLOTS=8
need w17 && build w17 0 -P tb_p10_source_loader.MAXW=17
need ns  && build ns 1 -P tb_p10_source_loader.INIT_SWEEP=0
if (( ! NOFLOW )); then
  FF="$OUT/sl_flow.f"
  { print -r -- "$HERE/tb_p10_source_loader_flow.v"; print -r -- "$HERE/p10_sl_ddr_model.v"; for f in $DUT_SRC; do print -r -- "$f"; done
    for m in $CF eits_conv_parent_adapter eits_conv_tile_controller eits_weight_bank eits_weight_bank_core_guarded \
             eits_shared_numeric_domain eits_compute_array eits_mac_pe eits_dot16 eits_requant_lane eits_rq_transaction_shim; do
      print -r -- "$CANON/$m.v"; done; print -r -- "$PRIM"; } > $FF
  cc=(iverilog -g2012 -Wall -Wno-timescale -DDUT_MODULE=$DUT_MOD -s tb_p10_source_loader_flow -o "$OUT/flow.vvp" -f $FF)
  say "CMD: ${cc[*]}"
  "${cc[@]}" > "$OUT/compile_flow.log" 2>&1 || { echo "COMPILE ERROR (flow), see $OUT/compile_flow.log"
    grep -v 'prim_sim.v' "$OUT/compile_flow.log" | head -8; echo "TB_P10_SOURCE_LOADER: FAIL (compile error, flow)"; exit 4; }
  grep -v 'prim_sim.v' "$OUT/compile_flow.log" | grep -v 'rtl_canonical' | grep -i 'warning\|error' | head -5
fi

# ------------------------------------------------------------------------------------------------ simulations
typeset -a PIDS
running() { local n=0 p; for p in $PIDS; do kill -0 $p 2>/dev/null && n=$(( n + 1 )); done; print -r -- $n; }
launch() {   # launch <name> <workdir> <vvp> args...   (at most JOBS simulations at a time)
  local name=$1 wd=$2 vvpf=$3; shift 3
  while (( $(running) >= JOBS )); do sleep 1; done
  say "CMD: (cd $wd && vvp -n $vvpf $*)  > $OUT/run_$name.log"
  ( cd "$wd" && vvp -n "$vvpf" "$@" > "$OUT/run_$name.log" 2>&1; print -r -- $? > "$OUT/run_$name.rc" ) &
  PIDS+=($!)
}
rm -f $OUT/run_*.rc
names=()
for r in $RUNS; do
  f=(${(s:|:)r}); n=$f[1]; v=$f[2]; a=$f[3]
  sel $n || continue
  names+=($n)
  launch $n "$OUT" "$OUT/tb_$v.vvp" +VECDIR=$OUT/vec ${=a}
done
if (( ! NOFLOW )); then
  cases=(${(f)"$(python3 -B $ROOT/Verification/oracle/p10_sl_flow_gen.py --list --repo-root $ROOT)"})
  prof=("+LAT=12" "+LAT=4 +JIT=24" "+LAT=8 +RQSTALL=30 +GAP=30" "+LAT=16 +JIT=8" "+LAT=4 +GAP=50 +RQSTALL=50")
  i=0
  for c in $cases; do
    sel flow_$c || sel flow || continue
    mkdir -p "$OUT/flow/$c"
    python3 -B $ROOT/Verification/oracle/p10_sl_flow_gen.py $c "$OUT/flow/$c" --repo-root $ROOT > "$OUT/flow/$c/gen.log" 2>&1 \
      || { echo "flow generator FAILED for $c (see $OUT/flow/$c/gen.log)"; tail -3 "$OUT/flow/$c/gen.log"; echo "TB_P10_SOURCE_LOADER: FAIL (flow vectors $c)"; exit 1; }
    names+=(flow_$c)
    launch flow_$c "$OUT/flow/$c" "$OUT/flow.vvp" ${=prof[$(( i % ${#prof} + 1 ))]}
    (( i++ ))
  done
fi
wait

# ------------------------------------------------------------------------------------------------ judge
total_checks=0; total_err=0; nfail=0; summary=()
for n in $names; do
  log="$OUT/run_$n.log"; rc=$(<"$OUT/run_$n.rc" 2>/dev/null)
  line=$(grep -E '^TB_P10_SOURCE_LOADER(_FLOW)?: (PASS|FAIL)' "$log" | tail -1)
  grep -E '^(SL-T5|SL-INFO|SL-MUT|FLOW: DUT fault)' "$log" | cut -c1-200 | sed "s/^/[$n] /" | head -40
  if [[ -z $line ]]; then
    echo "[$n] NO VERDICT (vvp rc=${rc:-?}, see $log)"; tail -5 "$log"; (( nfail++ )); summary+=("$n: NO-VERDICT"); continue
  fi
  c=${${line#*checks=}%% *}; e=${line##*errors=}; e=${e%% *}
  total_checks=$(( total_checks + c ))
  if [[ $line == *": PASS "* && ${rc:-1} -eq 0 ]]; then
    summary+=("$n: PASS checks=$c"); echo "[$n] $line"
  else
    (( nfail++ )); total_err=$(( total_err + ${e:-1} )); summary+=("$n: FAIL checks=$c errors=$e (rc=$rc)")
    echo "[$n] $line"; grep -E '^(TB: ERROR|FLOW: MISMATCH|TB_P10_SOURCE_LOADER_FLOW: FAIL)' "$log" | head -14 | cut -c1-230 | sed "s/^/[$n]   /"
  fi
done
print -r -- "SL-SUMMARY: ${(j:; :)summary}"

# ------------------------------------------------------------------------------------------------ mutation test of the testbench
if (( MUTANTS )); then
  say "MUTATION TEST of the testbench (port-level mutants of the DUT outputs, then the planted bugs of the reference DUT)"
  survivors=()
  # (a) port-level mutants: the author DUT (or --dut-src) with one corrupted output; the testbench must FAIL on every one
  need h0 || build h0 0
  for m in 1:100 2:100 3:100 5:50 6:50 7:50 9:30 10:30 11:5000; do
    id=${m%%:*}; k=${m##*:}
    ( cd "$OUT" && vvp -n tb_h0.vvp +VECDIR=$OUT/vec +PHASE=dirA +STRIDE=3 +MUT=$id +MUTK=$k ) > "$OUT/mut_port_$id.log" 2>&1
    l=$(grep -E '^TB_P10_SOURCE_LOADER: (PASS|FAIL)' "$OUT/mut_port_$id.log" | tail -1)
    if [[ $l == *FAIL* ]]; then echo "MUT port-level $id (item $k): killed ($l)"; else echo "MUT port-level $id (item $k): SURVIVED"; survivors+=("port$id"); fi
  done
  # (a2) negative control of the flow harness: one corrupted tensor byte in DDR must make the integration test FAIL
  if (( ! NOFLOW )); then
    rm -rf "$OUT/flow_neg"; mkdir -p "$OUT/flow_neg"
    python3 -B $ROOT/Verification/oracle/p10_sl_flow_gen.py dense "$OUT/flow_neg" --repo-root $ROOT > "$OUT/flow_neg/gen.log" 2>&1
    python3 -B - "$OUT/flow_neg/ddr.hex" <<'PYEOF'
import sys
p = sys.argv[1]
lines = open(p).read().split("\n")
i = 140                                   # a beat inside the tensor (tensor starts at byte 0x1000+: beat 128)
v = int(lines[i], 16) ^ (0x5A << 40)      # one byte of the beat
lines[i] = "%064x" % v
open(p, "w").write("\n".join(lines))
PYEOF
    ( cd "$OUT/flow_neg" && vvp -n "$OUT/flow.vvp" +LAT=12 ) > "$OUT/mut_flow_neg.log" 2>&1
    l=$(grep -E '^TB_P10_SOURCE_LOADER_FLOW: (PASS|FAIL)' "$OUT/mut_flow_neg.log" | tail -1)
    if [[ $l == *FAIL* ]]; then echo "MUT flow negative control (corrupted tensor byte): killed ($l)"; else echo "MUT flow negative control: SURVIVED"; survivors+=("flowneg"); fi
  fi
  # (b) planted bugs of the reference DUT: control (MUT 0) must pass, every other one must be killed by some phase
  RF="$OUT/sl_ref.f"
  { print -r -- "$HERE/tb_p10_source_loader.v"; print -r -- "$HERE/p10_sl_ddr_model.v"; print -r -- "$HERE/p10_sl_ref_dut.v"
    for m in $CF; do print -r -- "$CANON/$m.v"; done; print -r -- "$PRIM"; } > $RF
  battery=("+PHASE=dirA +STRIDE=2" "+PHASE=t6" "+PHASE=sweep" "+PHASE=fault" "+PHASE=reset +NRESET=4" "+PHASE=real +STRIDE=61 +PIPE=0"
           "+PHASE=rand +STRIDE=7" "+PHASE=safe" "+PHASE=flt")
  for id in 0 {1..33}; do
    cc=(iverilog -g2012 -Wno-timescale -DDUT_MODULE=p10_sl_ref_dut -DP10_SL_MUT=$id -P tb_p10_source_loader.HUBREAL=0 -s tb_p10_source_loader -o "$OUT/refm_$id.vvp" -f $RF)
    "${cc[@]}" > "$OUT/refm_$id.compile.log" 2>&1 || { echo "MUT ref $id: COMPILE-ERROR"; survivors+=("ref$id"); continue; }
    verdict=PASS; why=""
    for b in $battery; do
      ( cd "$OUT" && vvp -n refm_$id.vvp +VECDIR=$OUT/vec ${=b} ) > "$OUT/refm_$id.log" 2>&1
      l=$(grep -E '^TB_P10_SOURCE_LOADER: (PASS|FAIL)' "$OUT/refm_$id.log" | tail -1)
      if [[ $l != *PASS* ]]; then verdict=FAIL; why="${b%% *} ${l:-no verdict}"; break; fi
    done
    if (( id == 0 )); then
      if [[ $verdict == PASS ]]; then echo "MUT ref 0 (control): the testbench passes the unmutated reference DUT in all ${#battery} phases"
      else echo "MUT ref 0 (control FAILED): $why"; survivors+=("ref0-control"); fi
    else
      if [[ $verdict == FAIL ]]; then echo "MUT ref $id: killed by ${why}"; else echo "MUT ref $id: SURVIVED"; survivors+=("ref$id"); fi
    fi
  done
  if (( ${#survivors} )); then echo "SL-MUTANTS: SURVIVORS ${survivors[*]}"; (( nfail++ )); summary+=("mutants: SURVIVORS ${survivors[*]}")
  else echo "SL-MUTANTS: all mutants killed, control passes"; fi
fi

if (( nfail == 0 )); then
  echo "TB_P10_SOURCE_LOADER: PASS checks=$total_checks errors=0"; exit 0
else
  echo "TB_P10_SOURCE_LOADER: FAIL checks=$total_checks errors=$total_err"; exit 1
fi
