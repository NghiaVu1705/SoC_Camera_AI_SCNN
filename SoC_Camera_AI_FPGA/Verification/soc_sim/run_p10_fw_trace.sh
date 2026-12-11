#!/bin/zsh
# VI-13 + F5-03b: Compile P10 firmware tracer (EITS_P10_BUS_TRACE=1), emit BT trace from real
# P10 firmware drivers + program.bundle, replay trace on real eits_soc_top_p10 RTL, and verify
# committed HEAD v2 records + payload CRC-32 back with C firmware eits_head_parse/validate.
set -u
HERE=${0:A:h}
PKG=${HERE:h:h}
FW=$PKG/firmware/target/ae350_smoke
OUT=${1:-/tmp/eits_vi13_fw_trace}
rm -rf "$OUT" && mkdir -p "$OUT/bundle" || exit 2

# 1. Generate deterministic P10 program + record bundles (offline)
python3 -B "$FW/tools/gen_p10_program.py" \
  --repo-root "$PKG" --out "$OUT/bundle/program.bundle" --map "$OUT/bundle/program.map.json" \
  --hex-dir "$OUT/bundle/hex" > "$OUT/gen_prog.log" 2>&1 || { cat "$OUT/gen_prog.log"; exit 2; }
python3 -B "$PKG/src/rtl_p10/tools/gen_p10_records.py" \
  --repo-root "$PKG" --program-bundle "$OUT/bundle/program.bundle" --out "$OUT/bundle/records.bundle" \
  --map "$OUT/bundle/records.map.json" --hex-dir "$OUT/bundle/hex" --commands-hex "$OUT/bundle/hex" \
  > "$OUT/gen_rec.log" 2>&1 || { cat "$OUT/gen_rec.log"; exit 2; }

# 2. Build & run F5-03b firmware bus-trace emitter
cc -std=c11 -O1 -g -Wall -Wextra -Werror -DHOST_TEST -DEITS_P10_FW=1 -DEITS_P10_BUS_TRACE=1 \
  -I"$FW/src" -I"$FW/bsp" -I"$FW/tests" \
  "$FW/tests/host_p10_rtl_trace.c" "$FW/src/eits_engine.c" "$FW/src/eits_p10_jobs.c" \
  "$FW/src/eits_p10_pre.c" "$FW/src/eits_hostload.c" "$FW/src/eits_p10_bustrace.c" \
  "$FW/src/eits_program.c" "$FW/src/eits_head.c" "$FW/src/eits_crc.c" "$FW/src/eits_sha256.c" \
  "$FW/src/eits_p10_mem.c" -lm -o "$OUT/host_p10_rtl_trace" > "$OUT/fw_cc.log" 2>&1 || {
  cat "$OUT/fw_cc.log"; echo "TB_P10_FW_TRACE: FAIL fw compile"; exit 1;
}
"$OUT/host_p10_rtl_trace" emit "$OUT/bundle/program.bundle" "$OUT/fw_bustrace.txt" > "$OUT/fw_emit.log" 2>&1 || {
  cat "$OUT/fw_emit.log"; echo "TB_P10_FW_TRACE: FAIL fw emit"; exit 1;
}
cat "$OUT/fw_emit.log"

# 3. Compile & replay fw_bustrace.txt on real eits_soc_top_p10 RTL
CLOS="$OUT/p10c_files.txt"
zsh "$HERE/run_p10_top_elab.sh" --list p10c > "$CLOS" || exit 1
files=()
while IFS=$'\t' read -r tg p; do
  case "${p:t}" in
    ae350_stub.v)         files+=("$HERE/models/ae350_p10_stub.v") ;;
    ddr3_native_model.v)  files+=("$HERE/models/ddr3_p10_full_model.v") ;;
    *)                    files+=("$p") ;;
  esac
done < "$CLOS"

(
  cd "$OUT" && verilator --binary --timing -j 4 -Wno-fatal -Wno-lint -Wno-style \
    -Wno-TIMESCALEMOD -Wno-DEFPARAM -Wno-BLKSEQ -Wno-INITIALDLY \
    -I"$PKG/src/rtl_soc/cam" -DEITS_SEQ_MIN \
    --top-module tb_p10_fw_trace -Mdir obj_fw_trace -o fw_trace_vl \
    "$HERE/tb_p10_fw_trace.v" "${files[@]}"
) > "$OUT/compile.log" 2>&1 || { tail -n 40 "$OUT/compile.log"; echo "TB_P10_FW_TRACE: FAIL compile"; exit 1; }

timeout 600 "$OUT/obj_fw_trace/fw_trace_vl" +HEXDIR="$OUT/bundle/hex" +TRACE="$OUT/fw_bustrace.txt" +OUTBIN="$OUT/rtl_head.bin" | tee "$OUT/sim.log"
rc=${pipestatus[1]}
v=$(grep -E '^TB_P10_FW_TRACE: ' "$OUT/sim.log" | tail -1)
[[ $rc -eq 0 && $v == TB_P10_FW_TRACE:\ PASS* ]] || { echo "$v"; exit 1; }

# 4. Cross-verify real RTL head dump with firmware eits_head_parse() + eits_head_validate()
"$OUT/host_p10_rtl_trace" verify-head "$OUT/rtl_head.bin" 0x1234 59 1 | tee "$OUT/fw_verify.log"
rc2=${pipestatus[1]}
[[ $rc2 -eq 0 ]] || exit 1
echo "VI13_F5_03B: PASS (trace + RTL sim + firmware head CRC32 verify)"
