#!/bin/bash
# run_tensor_writer_tb.sh - regression of eits_p10_tensor_writer + eits_p10_head_writer (RTL Plan P12-06 / P8-05b,
# Verification Plan VM-13 / VM-17, work package WP3).  Nothing is written into the package: every product (vectors,
# builds, logs, ring dumps, summary) lives below OUT_DIR.
#
#   run_tensor_writer_tb.sh [OUT_DIR]               (default /tmp/eits_tensor_writer_tb)
#
# Steps
#   1  vectors: tools/tensor_writer_gen.py (program bundle, golden node outputs, reference rings; --selfcheck
#      reproduces the contract totals 3,939 commands / 311,040 write segments / 4,519,168 bytes)
#   2  tb_eits_p10_head_writer (Icarus + Verilator, 13 scenarios incl. ring wrap, ring full, watchdog 0x08, multi-ACK wait,
#      0x07, over-ack, reset, 32-bit pointer wrap through 2^32)
#   3  tb_eits_p10_tensor_writer around the REAL eits_output_store + vendor DPB model:
#        Verilator --binary --timing: every real S8 node of the program (65 nodes = all S8 commands), the 5 head
#        nodes, 12 random geometries, timing variants, ring tests, negative controls, reset sweep
#        Icarus: a short list of the same cases (the verdicts must agree on the short cases)
#   4  tensor_writer_check.py: head records written by the DUT -> CRC, reassembly, golden compare
#   5  LINT=1: Verilator -Wall --lint-only of both modules;  YOSYS=1: synth_gowin area estimate
#   6  MUTANTS=1: tensor_writer_mutants.py (every mutant must be killed)
# Environment: QUICK=1 (short case list only)  JOBS (parallel runs, default 2, never more than 2)  GOWIN (GowinIDE dir)
#   EITS_GOLDEN (golden dir)  SIMS="verilator iverilog" (default both)
# Exit status: 0 all PASS, 1 FAIL, 3 BLOCKED (tool / golden / vendor model missing or pin mismatch)
set -u
HERE="$(cd "$(dirname "$0")" && pwd)"
RTL="$(cd "$HERE/.." && pwd)"           # src/rtl_p10
FPGA="$(cd "$RTL/../.." && pwd)"        # SoC_Camera_AI_FPGA
OUT="${1:-/tmp/eits_tensor_writer_tb}"
GOWIN="${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}"
PRIM="$GOWIN/simlib/gw5a/prim_sim.v"
JOBS="${JOBS:-2}"; [ "$JOBS" -gt 2 ] && JOBS=2
SIMS="${SIMS:-verilator iverilog}"
QUICK="${QUICK:-0}"
for t in python3 iverilog vvp; do command -v $t > /dev/null || { echo "BLOCKED: $t not found"; exit 3; }; done
case " $SIMS " in *" verilator "*) command -v verilator > /dev/null || { echo "BLOCKED: verilator not found"; exit 3; } ;; esac
[ -r "$PRIM" ] || { echo "BLOCKED: vendor model $PRIM missing"; exit 3; }
PIN="$FPGA/Verification/pins/prim_sim.sha256"
if [ -r "$PIN" ]; then
    got=$(shasum -a 256 "$PRIM" | cut -c1-64); want=$(cut -c1-64 "$PIN")
    [ "$got" = "$want" ] || { echo "BLOCKED: vendor model SHA-256 mismatch (got $got, pinned $want)"; exit 3; }
fi
mkdir -p "$OUT/vec" "$OUT/logs" "$OUT/build" || exit 2
SUM="$OUT/summary.txt"; : > "$SUM"
fails=0
say() { echo "$@" | tee -a "$SUM"; }
verdict() {   # verdict <label> <rc> <logfile> <grep-pattern>
    if [ "$2" -eq 0 ] && grep -q "$4" "$3"; then say "PASS $1"; else say "FAIL $1 (log $3)"; fails=$((fails+1)); fi
}

say "== 1. vectors"
python3 -B "$HERE/tensor_writer_gen.py" --out "$OUT/vec" --selfcheck \
    --cases "s8all,heads,rand:20261111:12,pair:20261111:6,hw:20261111:40" > "$OUT/logs/gen.log" 2>&1
rc=$?
if [ $rc -eq 3 ]; then say "BLOCKED: golden data not available (EITS_GOLDEN)"; exit 3; fi
grep "selfcheck" "$OUT/logs/gen.log" | tee -a "$SUM"
[ $rc -eq 0 ] || { say "FAIL vector generation (see $OUT/logs/gen.log)"; exit 1; }
VEC="$OUT/vec"
python3 -B "$HERE/tensor_writer_crc_gen.py" --selftest > "$OUT/logs/crc_selftest.log" 2>&1
verdict "CRC-32 mask table equals the serial reference and zlib.crc32" $? "$OUT/logs/crc_selftest.log" "TW-CRC: table matches"
python3 -B "$HERE/tensor_writer_crc_gen.py" --check "$RTL/eits_p10_head_writer.v" > "$OUT/logs/crc_check.log" 2>&1
verdict "eits_p10_head_writer.v contains the generated CRC_M literal" $? "$OUT/logs/crc_check.log" "contains the generated"

say "== 2. head writer testbench (Icarus)"
iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_head_writer -o "$OUT/build/hw.vvp" \
    "$RTL/tb/tb_eits_p10_head_writer.v" "$RTL/eits_p10_head_writer.v" > "$OUT/logs/hw_build.log" 2>&1 \
    || { say "FAIL head writer TB compile (see $OUT/logs/hw_build.log)"; exit 1; }
vvp -n "$OUT/build/hw.vvp" +VECDIR="$VEC" +VERBOSE > "$OUT/logs/hw_run.log" 2>&1
verdict "tb_eits_p10_head_writer (13 scenarios)" $? "$OUT/logs/hw_run.log" "TB_P10_HEAD_WRITER: PASS"
grep "TB_P10_HEAD_WRITER: PASS" "$OUT/logs/hw_run.log" | tee -a "$SUM"
case " $SIMS " in *" verilator "*)
    ( cd "$OUT/build" && verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH --x-assign unique --x-initial unique \
        --top-module tb_eits_p10_head_writer -Mdir obj_hw -o tbh "$RTL/tb/tb_eits_p10_head_writer.v" "$RTL/eits_p10_head_writer.v" ) \
        > "$OUT/logs/hw_vl_build.log" 2>&1 || { say "FAIL head writer TB Verilator build (see $OUT/logs/hw_vl_build.log)"; exit 1; }
    "$OUT/build/obj_hw/tbh" +verilator+rand+reset+2 +verilator+seed+5 +VECDIR="$VEC" > "$OUT/logs/hw_vl_run.log" 2>&1
    verdict "tb_eits_p10_head_writer (Verilator, random initial state)" $? "$OUT/logs/hw_vl_run.log" "TB_P10_HEAD_WRITER: PASS"
    grep "TB_P10_HEAD_WRITER: PASS" "$OUT/logs/hw_vl_run.log" | tee -a "$SUM"
    ;;
esac

say "== 3. tensor writer testbench"
TWSRC=("$RTL/tb/tb_eits_p10_tensor_writer.v" "$RTL/eits_p10_tensor_writer.v" "$RTL/eits_p10_head_writer.v"
       "$FPGA/src/rtl_canonical/eits_output_store.v" "$FPGA/src/rtl_canonical/eits_output_store_core.v")
python3 -B -c "
import re,sys
src=open(sys.argv[1]).read()
out=''
for n in ('GSR','DPB'):
    m=re.search(r'^module\s+%s\s*[\(#;]'%n,src,re.M)
    out+=src[m.start():src.index('endmodule',m.start())+9]+'\n'
open(sys.argv[2],'w').write(out)" "$PRIM" "$OUT/build/prim_dpb_gsr.v"
ALL=$(ls "$VEC"/*.cfg.hex | sed 's#.*/##; s#\.cfg\.hex##' | grep -v "^pair_")
SHORT="s8_n049_helmet_b2_pw s8_n075_ocr_b3_dw s8_n082_ocr_context_1x5 rand_20261111_00 rand_20261111_03 rand_20261111_05 rand_20261111_06 rand_20261111_09 head_n059_helmet_logits head_n071_plate_corners head_n083_ocr_ctc_head head_n039_coarse_vehicle_head"
runcase() {   # runcase <exe-kind: vvp|vl> <build-dir> <label> <case> [plusargs...]
    local kind=$1 bdir=$2 label=$3 case=$4; shift 4
    local log="$OUT/logs/${label}.log" rl="$OUT/logs/rl_${label}"
    mkdir -p "$rl"
    if [ "$kind" = vl ]; then "$bdir/obj/tbw" +verilator+rand+reset+2 +verilator+seed+${VLSEED:-17} +VECDIR="$VEC" +CASE="$case" +OUTDIR="$rl" ${RLX:-} "$@" > "$log" 2>&1
    else vvp -n "$bdir/tw.vvp" +VECDIR="$VEC" +CASE="$case" +OUTDIR="$rl" ${RLX:-} "$@" > "$log" 2>&1; fi
    local rc=$?
    if [ $rc -eq 0 ] && grep -q "TB_P10_TENSOR_WRITER: PASS" "$log"; then echo "PASS $label"; else echo "FAIL $label (log $log)"; fi
}

run_list() {  # run_list <kind> <bdir> <tag> <cases...>   (JOBS parallel)
    local kind=$1 bdir=$2 tag=$3; shift 3
    local pids=() n=0
    for c in "$@"; do
        runcase "$kind" "$bdir" "${tag}_$c" "$c" >> "$OUT/logs/list_$tag.txt" &
        pids+=($!); n=$((n+1))
        if [ $((n % JOBS)) -eq 0 ]; then wait; fi
    done
    wait
}

case " $SIMS " in *" verilator "*)
    say "-- Verilator build"
    ( cd "$OUT/build" && verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-UNOPTFLAT \
        --x-assign unique --x-initial unique --top-module tb_eits_p10_tensor_writer -Mdir obj -o tbw "${TWSRC[@]}" prim_dpb_gsr.v ) > "$OUT/logs/vl_build.log" 2>&1 \
        || { say "FAIL Verilator build (see $OUT/logs/vl_build.log)"; exit 1; }
    rm -f "$OUT/logs/list_vl.txt"
    if [ "$QUICK" = 1 ]; then CASELIST="$SHORT"; else CASELIST="$ALL"; fi
    say "-- Verilator: ${CASELIST// / } ..." | cut -c1-120
    run_list vl "$OUT/build" vl $CASELIST
    cat "$OUT/logs/list_vl.txt" >> "$SUM"
    nfail=$(grep -c '^FAIL' "$OUT/logs/list_vl.txt"); npass=$(grep -c '^PASS' "$OUT/logs/list_vl.txt")
    say "Verilator cases: $npass PASS, $nfail FAIL"; fails=$((fails+nfail))
    # the same list again with other random timing (DDR ready / ack latency / store write / done pop) and other random initial state
    if [ "$QUICK" != 1 ]; then
        rm -f "$OUT/logs/list_vls.txt"
        RLX="+SEED=11 +RDYPCT=35 +ACKMAX=40 +FILLPCT=60" VLSEED=23 run_list vl "$OUT/build" vls1 $CASELIST
        RLX="+SEED=12 +RDYPCT=95 +ACKMIN=1 +ACKMAX=70 +FILLPCT=100 +POPPCT=100" VLSEED=29 run_list vl "$OUT/build" vls2 $CASELIST
        RLX=""
        cat "$OUT/logs/list_vls1.txt" "$OUT/logs/list_vls2.txt" >> "$SUM"
        nfail=$(cat "$OUT/logs/list_vls1.txt" "$OUT/logs/list_vls2.txt" | grep -c '^FAIL'); npass=$(cat "$OUT/logs/list_vls1.txt" "$OUT/logs/list_vls2.txt" | grep -c '^PASS')
        say "Verilator timing sweeps (2 more seeds of the whole list): $npass PASS, $nfail FAIL"; fails=$((fails+nfail))
    fi
    # timing variants, ring tests, negative controls, reset sweep (small cases)
    rm -f "$OUT/logs/list_vlx.txt"
    ex() { runcase vl "$OUT/build" "vlx_$1" "$2" "${@:3}" >> "$OUT/logs/list_vlx.txt"; }
    ex perf_n004 s8_n004_coarse_s3_pw +PERF +RDYPCT=100 +ACKMIN=12 +ACKMAX=12 +FILLPCT=100 +POPPCT=100
    ex stall_n049 s8_n049_helmet_b2_pw +RDYPCT=25 +FILLPCT=40 +POPPCT=20 +ACKMIN=1 +ACKMAX=60 +SEED=7
    ex slowack_n049 s8_n049_helmet_b2_pw +RDYPCT=100 +ACKMIN=70 +ACKMAX=90
    ex fast_rand01 rand_20261111_01 +RDYPCT=100 +ACKMIN=1 +ACKMAX=1 +FILLPCT=100 +POPPCT=100
    ex seed2_rand07 rand_20261111_07 +SEED=2 +RDYPCT=45
    ex seed3_rand04 rand_20261111_04 +SEED=3 +RDYPCT=85 +ACKMAX=40
    for inj in mask pixel target format shape shape2 shape3 shape4 shape5 shape6 shape7 wrerr nowdone stray; do ex inj_$inj rand_20261111_01 +INJ=$inj; done
    ex negcert rand_20261111_01 +NEGCERT
    for k in 0 1 2 3 4 5; do ex pair_$k pair_20261111_0${k}_a +CASE2=pair_20261111_0${k}_b +CASE3=pair_20261111_0${k}_c; done
    # S8 and HEAD jobs back to back in one simulation without a reset (a model: S8 nodes, then its head)
    ex mixed_helmet s8_n057_helmet_b6_pw +CASE2=head_n059_helmet_logits +CASE3=s8_n050_helmet_b3_dw +CASE4=head_n083_ocr_ctc_head
    ex mixed_plate s8_n070_plate_refine_dw +CASE2=head_n071_plate_corners +CASE3=s8_n049_helmet_b2_pw +CASE4=head_n071_plate_corners
    ex head_noack head_n046_coarse_rider_head +MODE=noack +WDLIMIT=1500
    ex head_late head_n046_coarse_rider_head +MODE=late +WDLIMIT=1500 +ACKDLY=0
    ex head_slowack head_n039_coarse_vehicle_head +ACKDLY=400 +SEED=5
    ex head_fastack head_n071_plate_corners +ACKDLY=0 +RDYPCT=100
    for r in 3 9 17 33 60 100 180 260; do ex rstat_$r rand_20261111_01 +RSTAT=$r; done
    for r in 5 40 120; do ex rstat_head_$r head_n083_ocr_ctc_head +RSTAT=$r; done
    cat "$OUT/logs/list_vlx.txt" >> "$SUM"
    nfail=$(grep -c '^FAIL' "$OUT/logs/list_vlx.txt"); npass=$(grep -c '^PASS' "$OUT/logs/list_vlx.txt")
    say "Verilator variants/negative controls: $npass PASS, $nfail FAIL"; fails=$((fails+nfail))
    ;;
esac
case " $SIMS " in *" iverilog "*)
    say "-- Icarus build"
    iverilog -g2012 -Wno-timescale -s tb_eits_p10_tensor_writer -o "$OUT/build/tw.vvp" "${TWSRC[@]}" "$PRIM" \
        > "$OUT/logs/iv_build.log" 2>&1 || { say "FAIL Icarus build (see $OUT/logs/iv_build.log)"; exit 1; }
    rm -f "$OUT/logs/list_iv.txt"
    run_list vvp "$OUT/build" iv $SHORT
    cat "$OUT/logs/list_iv.txt" >> "$SUM"
    nfail=$(grep -c '^FAIL' "$OUT/logs/list_iv.txt"); npass=$(grep -c '^PASS' "$OUT/logs/list_iv.txt")
    say "Icarus short cases: $npass PASS, $nfail FAIL"; fails=$((fails+nfail))
    # negative controls, chained cases and a reset on the Icarus build too (X-pessimistic: uninitialised state shows up)
    rm -f "$OUT/logs/list_ivx.txt"
    exi() { runcase vvp "$OUT/build" "ivx_$1" "$2" "${@:3}" >> "$OUT/logs/list_ivx.txt"; }
    for inj in mask shape shape6 wrerr nowdone; do exi inj_$inj rand_20261111_01 +INJ=$inj; done
    exi negcert rand_20261111_01 +NEGCERT
    exi pair_0 pair_20261111_00_a +CASE2=pair_20261111_00_b +CASE3=pair_20261111_00_c
    exi mixed_helmet s8_n057_helmet_b6_pw +CASE2=head_n059_helmet_logits +CASE3=s8_n050_helmet_b3_dw +CASE4=head_n083_ocr_ctc_head
    exi rstat_17 rand_20261111_01 +RSTAT=17
    exi rstat_head_40 head_n083_ocr_ctc_head +RSTAT=40
    exi head_noack head_n046_coarse_rider_head +MODE=noack +WDLIMIT=1500
    cat "$OUT/logs/list_ivx.txt" >> "$SUM"
    nfail=$(grep -c '^FAIL' "$OUT/logs/list_ivx.txt"); npass=$(grep -c '^PASS' "$OUT/logs/list_ivx.txt")
    say "Icarus variants/negative controls: $npass PASS, $nfail FAIL"; fails=$((fails+nfail))
    ;;
esac

say "== 4. head records written by the DUT: CRC, reassembly, golden"
HEADS=$(ls "$VEC"/head_*.cfg.hex | sed 's#.*/##; s#\.cfg\.hex##')
: > "$OUT/logs/check.log"; chk_rc=0
for h in $HEADS; do
    for tag in vl iv; do     # the record logs of the Verilator run and of the Icarus run (when the case ran there)
        d="$OUT/logs/rl_${tag}_$h"
        [ -s "$d/$h.ringlog.hex" ] || continue
        python3 -B "$HERE/tensor_writer_check.py" --vecdir "$VEC" --logdir "$d" --case "$h" >> "$OUT/logs/check.log" 2>&1 || chk_rc=1
    done
done
cat "$OUT/logs/check.log" | tee -a "$SUM"; grep -q "TW-CHECK: PASS" "$OUT/logs/check.log" || chk_rc=1
[ $chk_rc -eq 0 ] || fails=$((fails+1))

if [ "${LINT:-0}" = 1 ]; then
    say "== 5. lint"
    verilator --lint-only -Wall --top-module eits_p10_tensor_writer "$RTL/eits_p10_tensor_writer.v" "$RTL/eits_p10_head_writer.v" \
        > "$OUT/logs/lint_tw.log" 2>&1; rc=$?
    verdict "Verilator -Wall tensor writer + head writer" $rc "$OUT/logs/lint_tw.log" "Walltime"
    verilator --lint-only -Wall --top-module eits_p10_head_writer "$RTL/eits_p10_head_writer.v" > "$OUT/logs/lint_hw.log" 2>&1; rc=$?
    verdict "Verilator -Wall head writer" $rc "$OUT/logs/lint_hw.log" "Walltime"
fi
if [ "${YOSYS:-0}" = 1 ]; then
    say "== 5b. yosys area estimate (synth_gowin -family gw5a, no BRAM/LUTRAM, no IOB)"
    for t in eits_p10_head_writer eits_p10_tensor_writer; do
        yosys -q -p "read_verilog -sv $RTL/eits_p10_head_writer.v $RTL/eits_p10_tensor_writer.v; synth_gowin -top $t -noiopads -nobram -nolutram -family gw5a; tee -o $OUT/logs/ya_$t.stat stat" \
            > "$OUT/logs/ya_$t.log" 2>&1
        say "$t: $(awk '/LUT[1-4]/{l+=$1} /ALU/{a+=$1} /DFF/{f+=$1} /MUX2_LUT/{m+=$1} END{print "LUT1-4 " l " ALU " a " FF " f " (MUX2_LUT5-8 " m ")"}' "$OUT/logs/ya_$t.stat")"
    done
fi
if [ "${MUTANTS:-0}" = 1 ]; then
    say "== 6. mutants"
    python3 -B "$HERE/tensor_writer_mutants.py" --out "$OUT/mut" --vecdir "$VEC" --jobs "$JOBS" > "$OUT/logs/mutants.log" 2>&1
    rc=$?; tail -n 60 "$OUT/logs/mutants.log" | tee -a "$SUM"; [ $rc -eq 0 ] || fails=$((fails+1))
fi
# totals of the main Verilator list (every real node + 12 random + head cases)
if ls "$OUT"/logs/vl_*.log > /dev/null 2>&1; then
    say "$(cat "$OUT"/logs/vl_*.log | grep 'TB_P10_TENSOR_WRITER: PASS' | sed 's/.*checks=\([0-9]*\).*jobs=\([0-9]*\) beats=\([0-9]*\) w1beats=\([0-9]*\).*/\1 \2 \3 \4/' | \
        awk '{c+=$1; j+=$2; b+=$3; w+=$4; n++} END{printf "main Verilator list: %d cases, %d checks, %d jobs, %d DDR tensor beats (W0), %d head ring beats (W1)", n, c, j, b, w}')"
fi
if [ $fails -eq 0 ]; then say "TENSOR_WRITER_REGRESSION: PASS"; exit 0; fi
say "TENSOR_WRITER_REGRESSION: FAIL ($fails)"; exit 1
