#!/bin/zsh
# Concurrent full-720p Camera + VFB + HDMI(dvi_tx_stub) + Preprocess + Engine demo parity runner.
set -u
HERE=${0:A:h}
PKG=${HERE:h:h}
OUT=${1:-/tmp/eits_p10_demo_concurrent}
rm -rf "$OUT" && mkdir -p "$OUT/bundle" || exit 2

python3 -B "$PKG/firmware/target/ae350_smoke/tools/gen_p10_program.py" \
  --repo-root "$PKG" --out "$OUT/bundle/program.bundle" --map "$OUT/bundle/program.map.json" \
  --hex-dir "$OUT/bundle/hex" > "$OUT/gen_prog.log" 2>&1 || { cat "$OUT/gen_prog.log"; exit 2; }
python3 -B "$PKG/src/rtl_p10/tools/gen_p10_records.py" \
  --repo-root "$PKG" --program-bundle "$OUT/bundle/program.bundle" --out "$OUT/bundle/records.bundle" \
  --map "$OUT/bundle/records.map.json" --hex-dir "$OUT/bundle/hex" --commands-hex "$OUT/bundle/hex" \
  > "$OUT/gen_rec.log" 2>&1 || { cat "$OUT/gen_rec.log"; exit 2; }

CLOS="$OUT/p10c_files.txt"
zsh "$HERE/run_p10_top_elab.sh" --list p10c > "$CLOS" || { echo "TB_P10_DEMO_CONCURRENT: FAIL closure"; exit 1; }
files=("$HERE/models/eits_cam_dvp_model.v" "$HERE/models/eits_cam_sccb_model.v")
while IFS=$'\t' read -r tg p; do
  case "${p:t}" in
    ae350_stub.v)         files+=("$HERE/models/ae350_p10_stub.v") ;;
    ddr3_native_model.v)  files+=("$HERE/models/ddr3_p10_full_model.v") ;;
    *)                    files+=("$p") ;;
  esac
done < "$CLOS"

if command -v verilator >/dev/null 2>&1; then
  (
    cd "$OUT" && verilator --binary --timing -j 2 -Wno-fatal -Wno-lint -Wno-style \
      -Wno-TIMESCALEMOD -Wno-DEFPARAM -Wno-BLKSEQ -Wno-INITIALDLY \
      -I"$PKG/src/rtl_soc/cam" -DEITS_SEQ_MIN \
      --top-module tb_p10_demo_concurrent -Mdir obj_demo -o demo_concurrent_vl \
      "$HERE/tb_p10_demo_concurrent.v" "${files[@]}"
  ) > "$OUT/compile.log" 2>&1
  if (( $? != 0 )); then
    tail -n 40 "$OUT/compile.log"
    echo "TB_P10_DEMO_CONCURRENT: FAIL compile"
    exit 1
  fi
  timeout 600 "$OUT/obj_demo/demo_concurrent_vl" +HEXDIR="$OUT/bundle/hex" | tee "$OUT/sim.log"
  rc=${pipestatus[1]}
  v=$(grep -E '^TB_P10_DEMO_CONCURRENT: ' "$OUT/sim.log" | tail -1)
  echo "$v"
  [[ $rc -eq 0 && $v == TB_P10_DEMO_CONCURRENT:\ PASS* ]]
  exit $?
fi
echo "BLOCKED: verilator missing"
exit 3
