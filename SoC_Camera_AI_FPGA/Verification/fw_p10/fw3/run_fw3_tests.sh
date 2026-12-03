#!/bin/sh
# run_fw3_tests.sh <OUTDIR> - independent verification suite of lane FW3 (head record v2, fragment reassembly, ROI decode,
# decode constants).  Everything is built and written below OUTDIR (nothing goes into the package).
#
#   FW3_SRC=<dir>      firmware src directory under test (default: the package's firmware/target/ae350_smoke/src);
#                      a mutated copy of it is how the mutation campaign drives this script
#   FW3_TOOLS=<dir>    directory holding gen_decode_header.py (default: the package's)
#   FW3_ONLY=a,b,c     run only these stages (oracle gen consts generator head headasm decode decode_bus roi roi_bus neg budget rtlx xbuild)
#   FW3_RTLX_HEADS=a,b heads of the RTL head-writer cross-check (default helmet,plate,ocr,vehicle; add rider for the 240-record head, ~13 min)
#   FW3_QUICK=1        smaller vector set
#   HOSTCC=cc          host compiler
#
# Verdict lines: "STAGE <name> PASS|FAIL ..." and a last line "FW3-VERIFY: ALL PASS" (exit 0) or "FW3-VERIFY: FAIL ..." (exit 1).
# Exit 3 = BLOCKED (golden data / tool missing).  FW3_STOP=1 stops at the first failing stage (mutation runs).
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${1:?usage: run_fw3_tests.sh <OUTDIR>}
FPGA=$(cd "$HERE/../../.." && pwd)
FWT=${FW3_FWT:-$FPGA/firmware/target/ae350_smoke}
SRC=${FW3_SRC:-$FWT/src}
BSP=${FW3_BSP:-$FWT/bsp}
TOOLS=${FW3_TOOLS:-$FWT/tools}
CC=${HOSTCC:-cc}
PY="python3 -B"
ONLY=${FW3_ONLY:-all}
QUICK=${FW3_QUICK:-0}
VEC=$OUT/vec
LOGS=$OUT/logs
mkdir -p "$OUT" "$VEC" "$LOGS" "$OUT/bin" "$OUT/obj"

CFLAGS="-std=c11 -O1 -g -Wall -Wextra -DHOST_TEST -I$SRC -I$BSP -I$HERE -I$VEC"
FWW="-Wshadow -Wconversion"
SAN="-fsanitize=undefined,address -fno-sanitize-recover=undefined"
NOB="-fno-builtin -D_FORTIFY_SOURCE=0"

FAILED=""
BLOCKED=""
NSTAGE=0
want() { [ "$ONLY" = all ] && return 0; case ",$ONLY," in *",$1,"*) return 0;; esac; return 1; }
result() { # result <stage> <rc> <log>
    NSTAGE=$((NSTAGE + 1))
    if [ "$2" -eq 0 ]; then echo "STAGE $1 PASS ($(tail -1 "$3" | cut -c1-110))"
    elif [ "$2" -eq 3 ]; then echo "STAGE $1 BLOCKED rc=3 (a required tool is missing, see $3)"; BLOCKED="$BLOCKED $1"
    else echo "STAGE $1 FAIL rc=$2 (log $3)"; FAILED="$FAILED $1"; fi
    if [ "${FW3_STOP:-0}" = 1 ] && [ "$2" -ne 0 ]; then echo "FW3-VERIFY: FAIL stages:$FAILED (stopped at the first failure)"; exit 1; fi
}
# compile one firmware source with the strict warning set; warnings are collected, not fatal; prints the object path
fwobj() { # fwobj <tag> <file.c> [extra flags]
    tag=$1; f=$2; shift 2
    mkdir -p "$OUT/obj/$tag"
    o="$OUT/obj/$tag/$(basename "$f" .c).o"
    "$CC" $CFLAGS $FWW $SAN "$@" -c "$f" -o "$o" 2>"$o.err"; rc=$?
    cat "$o.err" >> "$LOGS/fwwarnings_$tag.log"
    if [ $rc -ne 0 ]; then cat "$o.err" >&2; return 1; fi
    echo "$o"
}
count_warnings() { cat "$LOGS"/fwwarnings_*.log 2>/dev/null | grep -c 'warning:' ; }

if want oracle; then
    $PY "$HERE/fw3_gen.py" selftest > "$LOGS/oracle.log" 2>&1; result oracle $? "$LOGS/oracle.log"
fi

if want gen || [ "$ONLY" = all ]; then
    QA=""; [ "$QUICK" = 1 ] && QA="--quick"
    ( $PY "$HERE/fw3_gen.py" gen --out "$VEC" $QA && $PY "$HERE/fw3_gen.py" consts-table --out "$VEC/consts_table.inc" ) > "$LOGS/gen.log" 2>&1
    rc=$?; result gen $rc "$LOGS/gen.log"
    if [ $rc -eq 3 ]; then echo "FW3-VERIFY: BLOCKED (golden data)"; exit 3; fi
    [ $rc -ne 0 ] && { echo "FW3-VERIFY: FAIL (vector generation) $FAILED"; exit 1; }
fi

if want consts; then
    ( $PY "$HERE/fw3_gen.py" consts-audit --header "$SRC/eits_decode_consts.h" ) > "$LOGS/consts_audit.log" 2>&1
    result consts_audit $? "$LOGS/consts_audit.log"
    ( "$CC" $CFLAGS $SAN "$HERE/t_consts.c" -lm -o "$OUT/bin/t_consts" && "$OUT/bin/t_consts" "$VEC" ) > "$LOGS/t_consts.log" 2>&1
    result consts_c $? "$LOGS/t_consts.log"
fi

if want generator; then
    G="$TOOLS/gen_decode_header.py"
    H="$SRC/eits_decode_consts.h"
    CM="$OUT/cmut"
    (
        err=0
        $PY "$G" --check "$H" || { echo "generator --check of the committed header failed"; err=1; }
        $PY "$G" --stdout > "$OUT/gen_a.h" 2>/dev/null; $PY "$G" --stdout > "$OUT/gen_b.h" 2>/dev/null
        cmp -s "$OUT/gen_a.h" "$OUT/gen_b.h" || { echo "generator is not deterministic"; err=1; }
        cmp -s "$OUT/gen_a.h" "$H" || { echo "committed header differs from a fresh generation"; err=1; }
        $PY "$G" --out "$OUT/gen_c.h" >/dev/null 2>&1; cmp -s "$OUT/gen_c.h" "$H" || { echo "--out differs from the committed header"; err=1; }
        # tamper: one unit digit, one macro value, one removed line -> --check must exit non-zero
        sed 's/5981249u/5981250u/' "$H" > "$OUT/tamper1.h"; $PY "$G" --check "$OUT/tamper1.h" >/dev/null 2>&1 && { echo "--check accepted a changed unit"; err=1; }
        sed 's/(-262144)/(-262145)/' "$H" > "$OUT/tamper2.h"; $PY "$G" --check "$OUT/tamper2.h" >/dev/null 2>&1 && { echo "--check accepted a changed clamp"; err=1; }
        grep -v 'EITS_DECODE_OCR_BLANK' "$H" > "$OUT/tamper3.h"; $PY "$G" --check "$OUT/tamper3.h" >/dev/null 2>&1 && { echo "--check accepted a removed macro"; err=1; }
        { cat "$H"; echo "/* extra */"; } > "$OUT/tamper4.h"; $PY "$G" --check "$OUT/tamper4.h" >/dev/null 2>&1 && { echo "--check accepted an appended line"; err=1; }
        $PY "$G" --check "$OUT/does_not_exist.h" >/dev/null 2>&1 && { echo "--check accepted a missing file"; err=1; }
        $PY "$G" --self-test >/dev/null 2>&1 || { echo "generator --self-test fails"; err=1; }
        # contract damage
        $PY "$HERE/fw3_gen.py" contract-mutants --out "$CM" >/dev/null || err=1
        nf=0; nc=0; nstdout=0
        while read id exp; do
            $PY "$G" --contract-dir "$CM/$id" --stdout > "$CM/$id.out" 2> "$CM/$id.err"; rc=$?
            if [ "$exp" = fail ]; then
                nf=$((nf + 1))
                if [ $rc -eq 0 ]; then echo "SURVIVOR: contract damage '$id' was accepted silently"; err=1
                elif [ ! -s "$CM/$id.err" ] && [ ! -s "$CM/$id.out" ]; then echo "SURVIVOR: contract damage '$id' failed without a message"; err=1
                elif grep -q Traceback "$CM/$id.err"; then echo "NOTE: contract damage '$id' ends in an unhandled Python exception (rc=$rc)"
                elif [ ! -s "$CM/$id.err" ]; then nstdout=$((nstdout + 1)); fi
            else
                nc=$((nc + 1))
                if [ $rc -eq 0 ]; then cmp -s "$CM/$id.out" "$H" && { echo "SURVIVOR: contract change '$id' left the header identical"; err=1; }
                else echo "NOTE: contract change '$id' is refused (rc=$rc): $(head -1 "$CM/$id.out" | cut -c1-120)"; fi
            fi
        done < "$CM/LIST"
        echo "generator black box: $nf damaged contracts must fail, $nc changes must alter the header; $nstdout failures report on stdout (not stderr)"
        [ $err -eq 0 ] && echo "FW3-GENERATOR: PASS" || echo "FW3-GENERATOR: FAIL"
        exit $err
    ) > "$LOGS/generator.log" 2>&1
    result generator $? "$LOGS/generator.log"
fi

if want head; then
    (
        o1=$(fwobj head "$SRC/eits_head.c") && o2=$(fwobj head "$SRC/eits_crc.c") &&
        "$CC" $CFLAGS $SAN "$HERE/t_head.c" "$o1" "$o2" -o "$OUT/bin/t_head" && "$OUT/bin/t_head" "$VEC"
    ) > "$LOGS/t_head.log" 2>&1
    result head $? "$LOGS/t_head.log"
fi

if want headasm; then
    (
        o1=$(fwobj headasm "$SRC/eits_head.c") && o2=$(fwobj headasm "$SRC/eits_p10_headasm.c" $NOB) &&
        o3=$(fwobj headasm "$SRC/eits_p10_mem.c" $NOB) && o4=$(fwobj headasm "$SRC/eits_crc.c") &&
        "$CC" $CFLAGS $SAN $NOB "$HERE/t_headasm.c" "$HERE/fw3_memshim.c" "$o1" "$o2" "$o3" "$o4" -o "$OUT/bin/t_headasm" &&
        "$OUT/bin/t_headasm" "$VEC" $( [ "$QUICK" = 1 ] && echo quick )
    ) > "$LOGS/t_headasm.log" 2>&1
    result headasm $? "$LOGS/t_headasm.log"
fi

if want decode; then
    (
        o1=$(fwobj decode "$SRC/eits_decode.c") && o2=$(fwobj decode "$SRC/eits_math.c") && o3=$(fwobj decode "$SRC/eits_p10_mem.c") &&
        "$CC" $CFLAGS $SAN "$HERE/t_decode.c" "$o1" "$o2" "$o3" -lm -o "$OUT/bin/t_decode" && "$OUT/bin/t_decode" "$VEC"
    ) > "$LOGS/t_decode.log" 2>&1
    result decode $? "$LOGS/t_decode.log"
fi
if want decode_bus; then
    (
        o1=$(fwobj decodebus "$SRC/eits_decode.c" -DEITS_DECODE_BUS_MODEL $NOB) && o2=$(fwobj decodebus "$SRC/eits_math.c") &&
        o3=$(fwobj decodebus "$SRC/eits_p10_mem.c" $NOB) &&
        "$CC" $CFLAGS $SAN $NOB -DT_BUS "$HERE/t_decode.c" "$HERE/fw3_memshim.c" "$o1" "$o2" "$o3" -lm -o "$OUT/bin/t_decode_bus" &&
        "$OUT/bin/t_decode_bus" "$VEC"
    ) > "$LOGS/t_decode_bus.log" 2>&1
    result decode_bus $? "$LOGS/t_decode_bus.log"
fi

if want roi; then
    (
        o1=$(fwobj roi "$SRC/eits_p10_roi.c") && o2=$(fwobj roi "$SRC/eits_math.c") && o3=$(fwobj roi "$SRC/eits_p10_mem.c") &&
        "$CC" $CFLAGS $SAN "$HERE/t_roi.c" "$o1" "$o2" "$o3" -lm -o "$OUT/bin/t_roi" && "$OUT/bin/t_roi" "$VEC"
    ) > "$LOGS/t_roi.log" 2>&1
    result roi $? "$LOGS/t_roi.log"
fi
if want roi_bus; then
    (
        o1=$(fwobj roibus "$SRC/eits_p10_roi.c" -DEITS_DECODE_BUS_MODEL $NOB) && o2=$(fwobj roibus "$SRC/eits_math.c") &&
        o3=$(fwobj roibus "$SRC/eits_p10_mem.c" $NOB) &&
        "$CC" $CFLAGS $SAN $NOB -DT_BUS "$HERE/t_roi.c" "$HERE/fw3_memshim.c" "$o1" "$o2" "$o3" -lm -o "$OUT/bin/t_roi_bus" &&
        "$OUT/bin/t_roi_bus" "$VEC"
    ) > "$LOGS/t_roi_bus.log" 2>&1
    result roi_bus $? "$LOGS/t_roi_bus.log"
fi

if want neg; then
    # negative controls: a wrong expectation must make each test FAIL (the checks have teeth)
    (
        err=0
        NV="$OUT/negvec"; rm -rf "$NV"; mkdir -p "$NV"
        for f in "$VEC"/*; do ln -s "$f" "$NV/$(basename "$f")"; done
        # 1 decode: change the cell of the first golden detection
        rm "$NV/decode_ref.txt"; awk 'BEGIN{d=0} /^D /&&d==0{ $3=$3+1; d=1 } {print}' "$VEC/decode_ref.txt" > "$NV/decode_ref.txt"
        [ -x "$OUT/bin/t_decode" ] && { "$OUT/bin/t_decode" "$NV" > "$OUT/neg_decode.log" 2>&1 && { echo "NEG decode: tampered reference accepted"; err=1; } || echo "NEG decode: tampered reference rejected (expected)"; }
        # 2 roi: change one OCR text
        rm "$NV/roi_ref.txt"; awk '/^OCR /&&n==0{ $4="XX"; n=1 } {print}' "$VEC/roi_ref.txt" > "$NV/roi_ref.txt"
        [ -x "$OUT/bin/t_roi" ] && { "$OUT/bin/t_roi" "$NV" > "$OUT/neg_roi.log" 2>&1 && { echo "NEG roi: tampered reference accepted"; err=1; } || echo "NEG roi: tampered reference rejected (expected)"; }
        # 3 consts: change one unit
        rm "$NV/consts_expect.txt"; sed 's/^I EITS_DECODE_OCR_BLANK 35/I EITS_DECODE_OCR_BLANK 34/' "$VEC/consts_expect.txt" > "$NV/consts_expect.txt"
        [ -x "$OUT/bin/t_consts" ] && { "$OUT/bin/t_consts" "$NV" > "$OUT/neg_consts.log" 2>&1 && { echo "NEG consts: tampered expectation accepted"; err=1; } || echo "NEG consts: tampered expectation rejected (expected)"; }
        # 4 head/headasm: flip a byte of an expected tensor
        for t in "$NV"/t_plate_case00_corners.s32; do
            [ -L "$t" ] && { rm "$t"; cp "$VEC/t_plate_case00_corners.s32" "$t"; printf '\377' | dd of="$t" bs=1 seek=100 conv=notrunc 2>/dev/null; }
        done
        [ -x "$OUT/bin/t_headasm" ] && { "$OUT/bin/t_headasm" "$NV" quick > "$OUT/neg_headasm.log" 2>&1 && { echo "NEG headasm: tampered tensor accepted"; err=1; } || echo "NEG headasm: tampered tensor rejected (expected)"; }
        [ -x "$OUT/bin/t_head" ] && { "$OUT/bin/t_head" "$NV" > "$OUT/neg_head.log" 2>&1 && { echo "NEG head: tampered tensor accepted"; err=1; } || echo "NEG head: tampered tensor rejected (expected)"; }
        # 5 python audit: tampered header
        sed 's/EITS_DECODE_OCR_BLANK                        35u/EITS_DECODE_OCR_BLANK                        34u/' "$SRC/eits_decode_consts.h" > "$OUT/neg_hdr.h"
        $PY "$HERE/fw3_gen.py" consts-audit --header "$OUT/neg_hdr.h" > "$OUT/neg_audit.log" 2>&1 && { echo "NEG audit: tampered header accepted"; err=1; } || echo "NEG audit: tampered header rejected (expected)"
        [ $err -eq 0 ] && echo "FW3-NEGATIVE-CONTROLS: PASS" || echo "FW3-NEGATIVE-CONTROLS: FAIL"
        exit $err
    ) > "$LOGS/neg.log" 2>&1
    result neg $? "$LOGS/neg.log"
fi

if want budget; then
    ( $PY "$HERE/fw3_budget_xcheck.py" --work "$OUT/budget" ) > "$LOGS/budget.log" 2>&1
    result budget $? "$LOGS/budget.log"
fi

if want rtlx; then
    ( $PY "$HERE/fw3_rtl_xcheck.py" --work "$OUT/rtlx" --heads "${FW3_RTLX_HEADS:-helmet,plate,ocr,vehicle}" ) > "$LOGS/rtlx.log" 2>&1
    result rtlx $? "$LOGS/rtlx.log"
fi

if want xbuild; then
    (
        err=0
        XC=${CROSS:-riscv64-elf-}gcc
        for f in eits_head.c eits_p10_headasm.c eits_decode.c eits_p10_roi.c eits_math.c; do
            "$XC" -std=gnu11 -march=rv32imac_zicsr -mabi=ilp32 -mcmodel=medany -Os -g -ffreestanding -fno-builtin -ffunction-sections \
                -fdata-sections -fno-common -fno-tree-loop-distribute-patterns -Wall -Wextra -Werror -DEITS_P10_FW=1 -I"$BSP" -I"$SRC" \
                -c "$SRC/$f" -o "$OUT/obj/x_$f.o" || { echo "cross build of $f failed"; err=1; }
        done
        nw=$(count_warnings)
        echo "host warnings (-Wall -Wextra -Wshadow -Wconversion) in the firmware sources compiled by this run: $nw"
        [ $err -eq 0 ] && echo "FW3-XBUILD: PASS" || echo "FW3-XBUILD: FAIL"
        exit $err
    ) > "$LOGS/xbuild.log" 2>&1
    result xbuild $? "$LOGS/xbuild.log"
fi

echo "warnings in firmware sources (host, strict flags): $(count_warnings)"
grep -h "OBSERVATION" "$LOGS"/t_*.log 2>/dev/null | sort -u | sed 's/^/  /' | head -20
if [ -z "$FAILED" ]; then
    if [ -n "$BLOCKED" ]; then echo "FW3-VERIFY: ALL PASS ($NSTAGE stages; BLOCKED, not run:$BLOCKED)"; else echo "FW3-VERIFY: ALL PASS ($NSTAGE stages)"; fi
    exit 0
fi
echo "FW3-VERIFY: FAIL stages:$FAILED"
exit 1
