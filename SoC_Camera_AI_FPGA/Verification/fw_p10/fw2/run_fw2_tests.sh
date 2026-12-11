#!/bin/sh
# run_fw2_tests.sh - the independent verification suite of lane FW2 (boot loader, job model, preprocess driver, camera
# ring driver, traffic interface, event spool).  Written from Spec v2.4 Appendix D and the Firmware Plan rows F6-03..F6-06,
# F7-03 only; the Python oracles (fw2v_oracle.py) and the register-level hardware models (fw2v_hw.c, fw2v_ddr.c) are the
# suite's own.
#
#   run_fw2_tests.sh <OUTDIR> [--no-san] [--only jobs,pre,traffic,spool,camera,boot] [--data DIR] [--fw DIR]
#
#   <OUTDIR>  scratch directory outside the package (build products, bundles, logs); refused inside the package
#   --no-san  build without ASAN/UBSAN (default: -fsanitize=address,undefined like `make host-test`)
#   --only    run only these suites (jobs, pre, traffic, spool, camera, boot, pipe, mock)
#   --data    reuse bundles / vectors generated earlier into DIR (default: <OUTDIR>/data, generated now)
#   --fw      firmware target directory to test (default: the package's firmware/target/ae350_smoke); used by the
#             mutation runner to test a mutated copy of src/ with the same suite
#
# Every suite prints one verdict line  FW2V-<NAME>: PASS checks=N errors=0 | FAIL ...  and the script ends with
#   FW2V-ALL: PASS suites=N          (exit 0)    or    FW2V-ALL: FAIL ... (exit 1)
# Commands and logs: <OUTDIR>/logs/*.log.  Nothing is written into the package.

PYTHON="${PYTHON:-python3}"
CC_BIN="${CC:-cc}"
PYTHONDONTWRITEBYTECODE=1
export PYTHONDONTWRITEBYTECODE

usage() {
    sed -n '2,20p' "$0" >&2
    exit 2
}

SAN="-fsanitize=undefined,address -fno-sanitize-recover=undefined"
ONLY="jobs,pre,traffic,spool,camera,boot,pipe,mock"
DATA=""
FW_OVERRIDE=""
OUT=""
while [ $# -gt 0 ]; do
    case "$1" in
        --no-san) SAN="" ;;
        --only) shift; ONLY="$1" ;;
        --data) shift; DATA="$1" ;;
        --fw) shift; FW_OVERRIDE="$1" ;;
        -h|--help) usage ;;
        -*) echo "unknown option $1" >&2; usage ;;
        *) if [ -n "$OUT" ]; then usage; fi; OUT="$1" ;;
    esac
    shift
done
[ -n "$OUT" ] || usage

HERE=$(cd "$(dirname "$0")" && pwd -P) || exit 2
FPGA=$(cd "$HERE/../../.." && pwd -P) || exit 2
PKG=$(cd "$FPGA/.." && pwd -P) || exit 2
if [ -n "$FW_OVERRIDE" ]; then
    FW=$(cd "$FW_OVERRIDE" && pwd -P) || exit 2
else
    FW="$FPGA/firmware/target/ae350_smoke"
fi
mkdir -p "$OUT" || exit 2
OUT=$(cd "$OUT" && pwd -P) || exit 2
case "$OUT" in
    "$PKG"|"$PKG"/*) echo "FW2V-ALL: FAIL refusing to write inside the package: $OUT" >&2; exit 2 ;;
esac
mkdir -p "$OUT/build/obj" "$OUT/logs" "$OUT/links" || exit 2
# the package may live under a path with spaces (iCloud): everything below goes through space-free symlinks
ln -sfn "$FW" "$OUT/links/fw" && ln -sfn "$HERE" "$OUT/links/here" && ln -sfn "$FPGA" "$OUT/links/fpga" || exit 2
FW="$OUT/links/fw"
HERE="$OUT/links/here"
FPGA="$OUT/links/fpga"
[ -n "$DATA" ] || DATA="$OUT/data"
mkdir -p "$DATA" || exit 2
DATA=$(cd "$DATA" && pwd -P) || exit 2

ORACLE="$HERE/fw2v_oracle.py"
INC="-I$FW/src -I$FW/bsp -I$HERE"
# the firmware sources are compiled with the strict flags of `make host-test` and must not produce a warning
FWFLAGS="-std=c11 -O1 -g -Wall -Wextra -Wshadow -Wconversion -DHOST_TEST $INC $SAN"
# the suite's own sources: its models are not under test
TFLAGS="-std=c11 -O1 -g -Wall -Wextra -Wno-unused-function -DHOST_TEST $INC $SAN"
FAILED=""
NSUITES=0
STARTED=$(date +%s)

want() {
    case ",$ONLY," in *",$1,"*) return 0 ;; esac
    return 1
}

step() {
    # step <name> <logfile> <command...>: run, log the command and the output, return the exit status
    name="$1"
    log="$2"
    shift 2
    echo "FW2V: $name: $*" | sed "s|$FPGA|<fpga>|g; s|$OUT|<out>|g" >"$log"
    "$@" >>"$log" 2>&1
    return $?
}

# ---- 1. data: bundles, vectors ------------------------------------------------------------------------------------
if [ ! -r "$DATA/program.bundle" ] || [ ! -r "$DATA/records.bundle" ]; then
    step gen_program "$OUT/logs/gen_program.log" $PYTHON -B "$FW/tools/gen_p10_program.py" --repo-root "$FPGA" \
        --out "$DATA/program.bundle" --map "$DATA/program.map.json" || { cat "$OUT/logs/gen_program.log"; echo "FW2V-ALL: FAIL gen_p10_program.py"; exit 1; }
    step gen_records "$OUT/logs/gen_records.log" $PYTHON -B "$FPGA/src/rtl_p10/tools/gen_p10_records.py" --repo-root "$FPGA" \
        --program-bundle "$DATA/program.bundle" --out "$DATA/records.bundle" --map "$DATA/records.map.json" \
        --check --check-identity-overlay || { cat "$OUT/logs/gen_records.log"; echo "FW2V-ALL: FAIL gen_p10_records.py"; exit 1; }
fi
if [ ! -r "$DATA/pre_vectors.txt" ] || [ ! -r "$DATA/bundle_facts.txt" ] || [ ! -r "$DATA/variants/variants.txt" ]; then
    step oracle_selftest "$OUT/logs/oracle_selftest.log" $PYTHON -B "$ORACLE" selftest || { cat "$OUT/logs/oracle_selftest.log"; echo "FW2V-ALL: FAIL oracle self-test"; exit 1; }
    cat "$OUT/logs/oracle_selftest.log" | tail -1
    step oracle_vectors "$OUT/logs/oracle_vectors.log" sh -c "
        $PYTHON -B '$ORACLE' pre-vectors --out '$DATA/pre_vectors.txt' &&
        $PYTHON -B '$ORACLE' bundle-facts --program '$DATA/program.bundle' --records '$DATA/records.bundle' --out '$DATA/bundle_facts.txt' &&
        $PYTHON -B '$ORACLE' boot-variants --program '$DATA/program.bundle' --records '$DATA/records.bundle' --outdir '$DATA/variants'" ||
        { cat "$OUT/logs/oracle_vectors.log"; echo "FW2V-ALL: FAIL oracle vectors"; exit 1; }
fi

# ---- 2. firmware objects and the suite's models -------------------------------------------------------------------
OBJ="$OUT/build/obj"
build_fw() {
    # build_fw <src-name...>: compile $FW/src/<name>.c into $OBJ/<name>.o, strict flags, warnings are failures
    for n in "$@"; do
        [ -r "$OBJ/$n.o" ] && [ "$OBJ/$n.o" -nt "$FW/src/$n.c" ] && continue
        if ! $CC_BIN $FWFLAGS -c "$FW/src/$n.c" -o "$OBJ/$n.o" >"$OBJ/$n.log" 2>&1; then
            cat "$OBJ/$n.log"; echo "FW2V-ALL: FAIL compiling src/$n.c"; exit 1
        fi
        if grep -q 'warning:' "$OBJ/$n.log"; then
            cat "$OBJ/$n.log"
            echo "FW2V-WARN: src/$n.c compiles with warnings under the host-test flags"
            FAILED="$FAILED warn:$n"
        fi
    done
}
build_t() {
    for n in "$@"; do
        [ -r "$OBJ/$n.o" ] && [ "$OBJ/$n.o" -nt "$HERE/$n.c" ] && [ "$OBJ/$n.o" -nt "$HERE/fw2v_check.h" ] && [ "$OBJ/$n.o" -nt "$HERE/fw2v_hw.h" ] && continue
        if ! $CC_BIN $TFLAGS -c "$HERE/$n.c" -o "$OBJ/$n.o" >"$OBJ/$n.log" 2>&1; then
            cat "$OBJ/$n.log"; echo "FW2V-ALL: FAIL compiling $n.c"; exit 1
        fi
    done
}
build_t fw2v_hw fw2v_ddr

run_suite() {
    # run_suite <name> <exe> <args...>
    name="$1"
    exe="$2"
    shift 2
    NSUITES=$((NSUITES + 1))
    log="$OUT/logs/$name.log"
    echo "FW2V: $name: $exe $*" | sed "s|$FPGA|<fpga>|g; s|$OUT|<out>|g" >"$log"
    FW2V_PRINT_LIMIT="${FW2V_PRINT_LIMIT:-40}" timeout "${FW2V_TIMEOUT:-1800}" "$exe" "$@" >>"$log" 2>&1
    rc=$?
    tail -1 "$log"
    grep -h 'SOFT-FAIL\|NOTE' "$log" | head -3
    if [ $rc -ne 0 ]; then
        FAILED="$FAILED $name"
        grep -h ' FAIL ' "$log" | head -10
    fi
}

if want jobs; then
    build_fw eits_p10_jobs eits_engine eits_program eits_sha256 eits_crc eits_p10_mem
    build_t t_jobs
    $CC_BIN $FWFLAGS "$OBJ/t_jobs.o" "$OBJ/fw2v_hw.o" "$OBJ/fw2v_ddr.o" "$OBJ/eits_p10_jobs.o" "$OBJ/eits_engine.o" "$OBJ/eits_program.o" \
        "$OBJ/eits_sha256.o" "$OBJ/eits_crc.o" "$OBJ/eits_p10_mem.o" -o "$OUT/build/t_jobs" 2>"$OUT/logs/link_jobs.log" || { cat "$OUT/logs/link_jobs.log"; FAILED="$FAILED link:jobs"; }
    run_suite jobs "$OUT/build/t_jobs" "$DATA/program.bundle"
fi
if want pre; then
    build_fw eits_p10_pre eits_p10_mem
    build_t t_pre
    $CC_BIN $FWFLAGS "$OBJ/t_pre.o" "$OBJ/fw2v_hw.o" "$OBJ/fw2v_ddr.o" "$OBJ/eits_p10_pre.o" "$OBJ/eits_p10_mem.o" -o "$OUT/build/t_pre" 2>"$OUT/logs/link_pre.log" || { cat "$OUT/logs/link_pre.log"; FAILED="$FAILED link:pre"; }
    run_suite pre "$OUT/build/t_pre" "$DATA/pre_vectors.txt"
fi
if want traffic; then
    build_fw eits_traffic eits_p10_mem
    build_t t_traf
    $CC_BIN $FWFLAGS "$OBJ/t_traf.o" "$OBJ/fw2v_hw.o" "$OBJ/fw2v_ddr.o" "$OBJ/eits_traffic.o" "$OBJ/eits_p10_mem.o" -o "$OUT/build/t_traf" 2>"$OUT/logs/link_traf.log" || { cat "$OUT/logs/link_traf.log"; FAILED="$FAILED link:traffic"; }
    run_suite traffic "$OUT/build/t_traf"
fi
if want spool; then
    build_fw eits_spool eits_crc eits_p10_mem
    build_t t_spool
    $CC_BIN $FWFLAGS "$OBJ/t_spool.o" "$OBJ/fw2v_ddr.o" "$OBJ/eits_spool.o" "$OBJ/eits_crc.o" "$OBJ/eits_p10_mem.o" -o "$OUT/build/t_spool" 2>"$OUT/logs/link_spool.log" || { cat "$OUT/logs/link_spool.log"; FAILED="$FAILED link:spool"; }
    run_suite spool "$OUT/build/t_spool"
fi
if want camera; then
    build_fw eits_p10_camring eits_p10_mem
    build_t t_cam
    $CC_BIN $FWFLAGS "$OBJ/t_cam.o" "$OBJ/fw2v_hw.o" "$OBJ/fw2v_ddr.o" "$OBJ/eits_p10_camring.o" "$OBJ/eits_p10_mem.o" -o "$OUT/build/t_cam" 2>"$OUT/logs/link_cam.log" || { cat "$OUT/logs/link_cam.log"; FAILED="$FAILED link:camera"; }
    run_suite camera "$OUT/build/t_cam"
fi
if want boot; then
    build_fw eits_p10_boot eits_p10_jobs eits_engine eits_hostload eits_program eits_sha256 eits_crc eits_cobs eits_p10_mem eits_time
    build_t t_boot
    $CC_BIN $FWFLAGS "$OBJ/t_boot.o" "$OBJ/fw2v_hw.o" "$OBJ/fw2v_ddr.o" "$OBJ/eits_p10_boot.o" "$OBJ/eits_p10_jobs.o" "$OBJ/eits_engine.o" \
        "$OBJ/eits_hostload.o" "$OBJ/eits_program.o" "$OBJ/eits_sha256.o" "$OBJ/eits_crc.o" "$OBJ/eits_cobs.o" "$OBJ/eits_p10_mem.o" "$OBJ/eits_time.o" \
        -o "$OUT/build/t_boot" 2>"$OUT/logs/link_boot.log" || { cat "$OUT/logs/link_boot.log"; FAILED="$FAILED link:boot"; }
    run_suite boot "$OUT/build/t_boot" "$DATA/program.bundle" "$DATA/records.bundle" "$DATA/bundle_facts.txt" "$DATA/variants/variants.txt"
fi

if want mock; then
    # the lane's own mock of the P10 top against the RTL rules (the mock is part of the lane's tests, read-only here)
    build_fw eits_engine eits_hostload eits_program eits_sha256 eits_crc eits_p10_mem eits_head
    $CC_BIN $TFLAGS -I"$FPGA/firmware/target/ae350_smoke/tests" -c "$HERE/t_mock_rtl.c" -o "$OBJ/t_mock_rtl.o" 2>"$OBJ/t_mock_rtl.log" || { cat "$OBJ/t_mock_rtl.log"; echo "FW2V-ALL: FAIL compiling t_mock_rtl.c"; exit 1; }
    MOCKSRC="$FPGA/firmware/target/ae350_smoke/tests/mock_p10_top.c"
    $CC_BIN $FWFLAGS -I"$FPGA/firmware/target/ae350_smoke/tests" -Wno-conversion -Wno-shadow "$MOCKSRC" -c -o "$OBJ/mock_p10_top.o" 2>"$OUT/logs/mock_cc.log" || { cat "$OUT/logs/mock_cc.log"; FAILED="$FAILED cc:mock"; }
    $CC_BIN $FWFLAGS "$OBJ/t_mock_rtl.o" "$OBJ/mock_p10_top.o" "$OBJ/eits_engine.o" "$OBJ/eits_hostload.o" "$OBJ/eits_program.o" "$OBJ/eits_sha256.o" \
        "$OBJ/eits_crc.o" "$OBJ/eits_p10_mem.o" "$OBJ/eits_head.o" -o "$OUT/build/t_mock_rtl" 2>"$OUT/logs/link_mock.log" || { cat "$OUT/logs/link_mock.log"; FAILED="$FAILED link:mock"; }
    run_suite mock "$OUT/build/t_mock_rtl"
fi
if want pipe; then
    # the lane's own host-side sender against the loader as a program (own DDR model, own image check)
    build_fw eits_p10_boot eits_p10_jobs eits_engine eits_hostload eits_program eits_sha256 eits_crc eits_cobs eits_p10_mem eits_time
    build_t t_boot_serve
    $CC_BIN $FWFLAGS "$OBJ/t_boot_serve.o" "$OBJ/fw2v_hw.o" "$OBJ/fw2v_ddr.o" "$OBJ/eits_p10_boot.o" "$OBJ/eits_p10_jobs.o" "$OBJ/eits_engine.o" \
        "$OBJ/eits_hostload.o" "$OBJ/eits_program.o" "$OBJ/eits_sha256.o" "$OBJ/eits_crc.o" "$OBJ/eits_cobs.o" "$OBJ/eits_p10_mem.o" "$OBJ/eits_time.o" \
        -o "$OUT/build/t_boot_serve" 2>"$OUT/logs/link_pipe.log" || { cat "$OUT/logs/link_pipe.log"; FAILED="$FAILED link:pipe"; }
    NSUITES=$((NSUITES + 1))
    echo "FW2V: pipe: fw2v_pipe_test.py --serve t_boot_serve --sender send_bundle.py" >"$OUT/logs/pipe.log"
    $PYTHON -B "$HERE/fw2v_pipe_test.py" --serve "$OUT/build/t_boot_serve" --sender "$FPGA/firmware/target/ae350_smoke/tools/send_bundle.py" \
        --program "$DATA/program.bundle" --records "$DATA/records.bundle" --workdir "$OUT/pipe" >>"$OUT/logs/pipe.log" 2>&1
    rc=$?
    tail -1 "$OUT/logs/pipe.log"
    if [ $rc -ne 0 ]; then
        FAILED="$FAILED pipe"
        grep -h ' FAIL ' "$OUT/logs/pipe.log" | head -10
    fi
fi

ELAPSED=$(( $(date +%s) - STARTED ))
if [ -z "$FAILED" ]; then
    echo "FW2V-ALL: PASS suites=$NSUITES elapsed=${ELAPSED}s"
    exit 0
fi
echo "FW2V-ALL: FAIL suites=$NSUITES failed:$FAILED elapsed=${ELAPSED}s"
exit 1
