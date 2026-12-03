#!/bin/bash
# run_conv_parent_tb.sh - CR-P0-05 / VC-02b regression of eits_p10_conv_parent.
#
#   run_conv_parent_tb.sh [OUT_DIR]
#
# Steps (all products go to OUT_DIR, default /tmp/eits_conv_parent_tb; nothing
# is written into the package):
#   1. record bundle: gen_p10_program.py, then gen_p10_records.py with
#      --check --check-identity-overlay (CR-P0-05 condition (c)) and
#      --commands-hex (the 3,939 tile x group commands, next to bundle.hex256)
#   2. tb_eits_p10_conv_parent against the canonical eits_conv_parent_adapter
#      on that bundle (+VECDIR, +REQUIRE_REAL: the real-command set must run),
#      exit status = TB status.  The TB runs the protocol suite (random legal
#      and illegal stimulus against a cycle model), the patched node variants,
#      the exhaustive/random tile sweeps, the real program commands and the
#      reset aborts.
#   3. MUTANTS=1: every mutant of conv_parent_mutants.py must FAIL the TB
#   4. LINT=1: Verilator -Wall lint of the module and Yosys synth/stat
# Extra TB plusargs can be given in TB_ARGS (for example "+NSWEEP=64 +NREAL=300
# +HSCYC=100000"; +NOREAL / +NOHS / +NOSWEEP skip a section, the verdict then
# only covers what ran: do not use them for sign-off).
set -u

HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "$HERE/.." && pwd)"          # src/rtl_p10
FPGA="$(cd "$RTL/../.." && pwd)"       # SoC_Camera_AI_FPGA
OUT="${1:-/tmp/eits_conv_parent_tb}"
TB_ARGS="${TB_ARGS:-}"
MUTANTS="${MUTANTS:-0}"
LINT="${LINT:-0}"
JOBS="${JOBS:-$(sysctl -n hw.ncpu 2>/dev/null || echo 4)}"

DUT="${DUT:-$RTL/eits_p10_conv_parent.v}"   # DUT=<file> runs a modified copy
TB="$RTL/tb/tb_eits_p10_conv_parent.v"
CANON="$FPGA/src/rtl_canonical/eits_conv_parent_adapter.v"

mkdir -p "$OUT/rec" || exit 2
rc=0

echo "== 1. record bundle"
python3 -B "$FPGA/firmware/target/ae350_smoke/tools/gen_p10_program.py" \
    --repo-root "$FPGA" --out "$OUT/rec/program.bundle" \
    --map "$OUT/rec/program.map.json" > "$OUT/gen_program.log" 2>&1 \
    || { echo "gen_p10_program FAILED (see $OUT/gen_program.log)"; exit 2; }
python3 -B "$RTL/tools/gen_p10_records.py" --repo-root "$FPGA" \
    --program-bundle "$OUT/rec/program.bundle" --out "$OUT/rec/records.bundle" \
    --map "$OUT/rec/records.map.json" --hex-dir "$OUT/rec/hex" \
    --commands-hex "$OUT/rec/hex" \
    --check --check-identity-overlay > "$OUT/gen_records.log" 2>&1 \
    || { echo "gen_p10_records FAILED (see $OUT/gen_records.log)"; exit 2; }
tail -2 "$OUT/gen_records.log"

echo "== 2. testbench"
iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_conv_parent \
    -o "$OUT/tb.vvp" "$TB" "$DUT" "$CANON" > "$OUT/tb_compile.log" 2>&1 \
    || { echo "TB compile FAILED (see $OUT/tb_compile.log)"; exit 2; }
# shellcheck disable=SC2086
vvp -n "$OUT/tb.vvp" +VECDIR="$OUT/rec/hex" +REQUIRE_REAL $TB_ARGS > "$OUT/tb_run.log" 2>&1
tbrc=$?
grep -E "TB_P10_CONV_PARENT: (KIND|cases|stalled|DENSE|node variants|bundle|real|HS|PASS|FAIL)" "$OUT/tb_run.log" | tail -24
echo "tb exit status $tbrc"
[ $tbrc -eq 0 ] || rc=1

if [ "$MUTANTS" = "1" ]; then
    echo "== 3. negative controls"
    mkdir -p "$OUT/mut"
    python3 -B "$HERE/conv_parent_mutants.py" --src "$DUT" --out "$OUT/mut" \
        > "$OUT/mut_gen.log" 2>&1 || { echo "mutant generation FAILED"; exit 2; }
    one() {
        m="$1"; n="$(basename "$m" .v)"
        iverilog -g2012 -Wno-timescale -s tb_eits_p10_conv_parent \
            -o "$OUT/mut/$n.vvp" "$TB" "$m" "$CANON" > "$OUT/mut/$n.compile.log" 2>&1 \
            || { echo "$n COMPILE_FAIL"; return; }
        vvp -n "$OUT/mut/$n.vvp" +VECDIR="$OUT/rec/hex" +REQUIRE_REAL +MAXERR=10 \
            > "$OUT/mut/$n.run.log" 2>&1
        r=$?
        v="$(grep -E "TB_P10_CONV_PARENT: (PASS|FAIL)" "$OUT/mut/$n.run.log" | tail -1 | cut -c1-90)"
        if [ $r -ne 0 ] && echo "$v" | grep -q FAIL; then
            echo "$n KILLED rc=$r :: $v"
        else
            echo "$n SURVIVED rc=$r :: ${v:-NO_VERDICT}"
        fi
    }
    # run the mutants JOBS at a time
    rm -f "$OUT/mut_results.unsorted"
    cnt=0
    for m in "$OUT"/mut/mut_*.v; do
        one "$m" >> "$OUT/mut_results.unsorted" &
        cnt=$((cnt + 1))
        if [ $((cnt % JOBS)) -eq 0 ]; then wait; fi
    done
    wait
    sort "$OUT/mut_results.unsorted" > "$OUT/mut_results.txt"; rm -f "$OUT/mut_results.unsorted"
    cat "$OUT/mut_results.txt"
    nk=$(grep -c " KILLED " "$OUT/mut_results.txt")
    nt=$(ls "$OUT"/mut/mut_*.v | wc -l | tr -d ' ')
    echo "mutants killed: $nk / $nt"
    [ "$nk" = "$nt" ] || rc=1
fi

if [ "$LINT" = "1" ]; then
    echo "== 4. lint / synthesis statistics"
    verilator --lint-only -Wall --top-module eits_p10_conv_parent "$DUT" \
        > "$OUT/lint_verilator.log" 2>&1
    lrc=$?
    echo "verilator -Wall rc=$lrc warnings=$(grep -c '%Warning' "$OUT/lint_verilator.log")"
    [ $lrc -eq 0 ] || rc=1
    yosys -p "read_verilog -sv $DUT; hierarchy -top eits_p10_conv_parent; synth -top eits_p10_conv_parent; stat" \
        > "$OUT/yosys_stat.log" 2>&1
    sed -n '/^4. Printing statistics/,/^End of script/p' "$OUT/yosys_stat.log" | grep -E 'cells|[$]_' 
fi

echo "run_conv_parent_tb: $([ $rc -eq 0 ] && echo PASS || echo FAIL)"
exit $rc
