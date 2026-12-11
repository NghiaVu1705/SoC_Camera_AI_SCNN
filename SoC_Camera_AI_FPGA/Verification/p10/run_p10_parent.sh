#!/bin/zsh
# run_p10_parent.sh - independent TB of the reduced conv parent eits_p10_conv_parent
# (VM-11 conv_parent, VC-02b second TB).  Three-way compare DUT / canonical
# eits_conv_parent_adapter / Python reference over the 3,939 command records of the
# 70 conv nodes + 14 NULL templates + synthetic sweeps + protocol scenarios.
#
# usage: run_p10_parent.sh <OUTDIR> [full|quick|mut]
#   full   (default) every set of the reference generator, two simulations in parallel
#   quick  directed scenarios + the first 300 items of every other set
#   mut    TB self-test: control run + 17 output mutations of the DUT; every mutation must FAIL
# Optional environment: P10_SEED=<n> changes the stall-generator seed (default 1).
# Everything is written below <OUTDIR> (never into the package).  The last line of
# the output is the verdict `TB_P10_PARENT: PASS checks=N errors=0` or `FAIL ...`;
# the exit status is 0 only for PASS.
set -u
setopt pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
  echo "usage: $0 <OUTDIR> [full|quick|mut]" >&2
  exit 2
fi
HERE=${0:a:h}
FPGA=${HERE:h}; FPGA=${FPGA:h}
PKG=${FPGA:h}
OUT=$1
MODE=${2:-full}
case $MODE in full|quick|mut) ;; *) echo "unknown mode $MODE" >&2; exit 2 ;; esac

OUTP=${OUT:A}
PKGP=${PKG:A}
if [[ $OUTP == $PKGP || $OUTP == $PKGP/* ]]; then
  echo "TB_P10_PARENT: FAIL refusing to write inside the package: $OUTP" >&2
  exit 2
fi
mkdir -p "$OUT" || exit 2
for t in iverilog vvp python3; do
  command -v $t >/dev/null 2>&1 || { echo "TB_P10_PARENT: BLOCKED missing tool $t" ; exit 2; }
done
mkdir -p "$OUT/logs" "$OUT/vec"

DUT_V="$FPGA/src/rtl_p10/eits_p10_conv_parent.v"
CAN_V="$FPGA/src/rtl_canonical/eits_conv_parent_adapter.v"
TB_V="$HERE/tb_p10_parent.v"
REF_PY="$HERE/p10_parent_ref.py"
GEN_PROGRAM="$FPGA/firmware/target/ae350_smoke/tools/gen_p10_program.py"
GEN_RECORDS="$FPGA/src/rtl_p10/tools/gen_p10_records.py"
for f in "$DUT_V" "$CAN_V" "$TB_V" "$REF_PY" "$GEN_PROGRAM" "$GEN_RECORDS"; do
  [[ -r "$f" ]] || { echo "TB_P10_PARENT: BLOCKED missing file $f"; exit 2; }
done
export PYTHONDONTWRITEBYTECODE=1

step() {   # step <name> <command...>: run, log, stop at the first failure
  local name=$1; shift
  local log="$OUT/logs/$name.log"
  echo "P10_PARENT: step $name"
  if ! "$@" > "$log" 2>&1; then
    echo "P10_PARENT: step $name FAILED (log $log)"; tail -20 "$log"
    echo "TB_P10_PARENT: FAIL step $name"
    exit 1
  fi
}

echo "P10_PARENT: dut sha256  $(shasum -a 256 "$DUT_V" | cut -d' ' -f1)  $DUT_V"
echo "P10_PARENT: canonical   $(shasum -a 256 "$CAN_V" | cut -d' ' -f1)  $CAN_V"
echo "P10_PARENT: mode=$MODE out=$OUT"

# ---- 1. stimulus: program bundle, record bundle (CR-P0-05 (c) checks), reference sets
step 01_program python3 -B "$GEN_PROGRAM" --repo-root "$FPGA" --out "$OUT/vec/program.bundle" \
     --map "$OUT/vec/program.map.json" --hex-dir "$OUT/vec/hex"
step 02_records python3 -B "$GEN_RECORDS" --repo-root "$FPGA" --program-bundle "$OUT/vec/program.bundle" \
     --out "$OUT/vec/records.bundle" --map "$OUT/vec/records.map.json" --hex-dir "$OUT/vec/hex" \
     --commands-hex "$OUT/vec/hex" --check --check-identity-overlay
step 03_ref_selftest python3 -B "$REF_PY" selftest
mkdir -p "$OUT/ref"
step 04_ref_gen python3 -B "$REF_PY" gen --vec-dir "$OUT/vec" --out "$OUT/ref"
cat "$OUT/logs/04_ref_gen.log" | sed 's/^/  /' | tail -12
NSETS=$(<"$OUT/ref/nsets.txt")

# ---- 2. build
echo "P10_PARENT: build (iverilog -g2012 -Wall)"
if ! iverilog -g2012 -Wall -Wno-timescale -s tb_p10_parent -o "$OUT/tb_p10_parent.vvp" \
      "$TB_V" "$DUT_V" "$CAN_V" > "$OUT/logs/05_compile.log" 2>&1; then
  echo "P10_PARENT: COMPILE FAILED"; tail -30 "$OUT/logs/05_compile.log"
  echo "TB_P10_PARENT: FAIL compile"
  exit 1
fi
if [[ -s "$OUT/logs/05_compile.log" ]]; then
  echo "P10_PARENT: compile warnings:"; head -20 "$OUT/logs/05_compile.log"
fi

# set masks by label (setnames.txt: "<name> <label>")
mask_of() {   # mask_of <label>...: bit mask of the sets carrying one of the labels
  local m=0 i=0 name label l
  while read -r name label; do
    for l in "$@"; do [[ $label == $l ]] && m=$(( m | (1 << i) )); done
    i=$((i + 1))
  done < "$OUT/ref/setnames.txt"
  printf '%x' $m
}
ALLMASK=$(printf '%x' $(( (1 << NSETS) - 1 )))
VVP="$OUT/tb_p10_parent.vvp"
COMMON=(+REFDIR="$OUT/ref" +NSETS=$NSETS +SEED=${P10_SEED:-1})

verdict_of() {   # verdict_of <logfile>: prints "PASS <checks>" / "FAIL <checks> <errors>" / "NONE"
  local line
  line=$(grep -E '^TB_P10_PARENT: (PASS|FAIL) ' "$1" | tail -1)
  if [[ -z $line ]]; then echo NONE; return; fi
  echo "$line"
}

final() {   # final <PASS|FAIL> <message...>
  local v=$1; shift
  echo "$*"
  [[ $v == PASS ]] && exit 0
  exit 1
}

# ---- 3. mutation self-test
if [[ $MODE == mut ]]; then
  SEL=$(mask_of dir)
  echo "P10_PARENT: control run (MUT=0) on the directed set"
  vvp -n "$VVP" "${COMMON[@]}" +SETSEL=$SEL > "$OUT/logs/mut0.log" 2>&1; rc0=$?
  v0=$(verdict_of "$OUT/logs/mut0.log")
  echo "P10_PARENT: MUT=0 rc=$rc0 $v0"
  killed=0; alive=()
  for m in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do
    vvp -n "$VVP" "${COMMON[@]}" +SETSEL=$SEL +MUT=$m > "$OUT/logs/mut$m.log" 2>&1; rc=$?
    v=$(verdict_of "$OUT/logs/mut$m.log")
    if [[ $rc -ne 0 && $v == "TB_P10_PARENT: FAIL"* ]]; then
      killed=$((killed + 1)); echo "P10_PARENT: MUT=$m killed ($v)"
    else
      alive+=($m); echo "P10_PARENT: MUT=$m SURVIVED rc=$rc ($v)"
    fi
  done
  if [[ $rc0 -eq 0 && $v0 == "TB_P10_PARENT: PASS"* && $killed -eq 17 ]]; then
    final PASS "TB_P10_PARENT: PASS checks=17 errors=0 (mutation self-test: control PASS, 17/17 mutants killed)"
  fi
  final FAIL "TB_P10_PARENT: FAIL mutation self-test: control rc=$rc0 ($v0), killed $killed/17, survivors: ${alive[*]:-none}"
fi

# ---- 4. simulation(s)
EXTRA=()
if [[ $MODE == quick ]]; then EXTRA=(+MAXITEM=300); fi
MA=$(mask_of dir real)
MB=$(mask_of shape kmask rand)
if [[ $MODE == quick ]]; then MA=$ALLMASK; MB=0; fi
echo "P10_PARENT: simulation A (sets mask 0x$MA) ${EXTRA[*]}"
vvp -n "$VVP" "${COMMON[@]}" +SETSEL=$MA "${EXTRA[@]}" > "$OUT/logs/simA.log" 2>&1 &
PA=$!
PB=0
if [[ $MB != 0 ]]; then
  echo "P10_PARENT: simulation B (sets mask 0x$MB) ${EXTRA[*]}"
  vvp -n "$VVP" "${COMMON[@]}" +SETSEL=$MB "${EXTRA[@]}" > "$OUT/logs/simB.log" 2>&1 &
  PB=$!
fi
wait $PA; RA=$?
RB=0
if [[ $PB -ne 0 ]]; then wait $PB; RB=$?; fi

total=0; bad=0; lines=()
: > "$OUT/logs/coverage_ids.txt"
for tag in A B; do
  log="$OUT/logs/sim$tag.log"
  [[ -f $log ]] || continue
  v=$(verdict_of "$log")
  rc=$RA; [[ $tag == B ]] && rc=$RB
  echo "P10_PARENT: simulation $tag rc=$rc: $v"
  grep -E 'TB_P10_PARENT: (set [0-9]+ done|COVERAGE|NOTE probe)' "$log" | grep -v 'COVERAGE id=' | sed 's/^TB_P10_PARENT: /  /'
  grep -E 'TB_P10_PARENT: COVERAGE id=' "$log" | sed "s/^TB_P10_PARENT: /sim$tag /" >> "$OUT/logs/coverage_ids.txt"
  if [[ $rc -eq 0 && $v == "TB_P10_PARENT: PASS checks="* ]]; then
    n=${${v#*checks=}%% *}
    total=$((total + n))
  else
    bad=1
    grep -E 'ERROR|timeout|not accepted|mismatch|FAIL' "$log" | head -40 | sed 's/^/  /'
  fi
done
if [[ $bad -eq 0 ]]; then
  final PASS "TB_P10_PARENT: PASS checks=$total errors=0"
fi
final FAIL "TB_P10_PARENT: FAIL see $OUT/logs/sim*.log"
