#!/bin/zsh
# P13-07 (T-08 / VI-12): Top-level 1280x720 camera -> tap -> camring -> DDR hub -> preprocess test runner.
set -u
HERE=${0:a:h}
PKG=${HERE:h:h}
OUT=${1:?usage: run_p10_cam720p_top.sh <OUTDIR>}
mkdir -p "$OUT" || exit 2

CLOS="$OUT/p10c_files.txt"
zsh "$HERE/run_p10_top_elab.sh" --list p10c > "$CLOS" || { echo "TB_P10_CAM720P_TOP: FAIL closure"; exit 1; }
files=("$HERE/models/eits_cam_dvp_model.v" "$HERE/models/eits_cam_sccb_model.v")
while IFS=$'\t' read -r tg p; do
  files+=("$p")
done < "$CLOS"

# Prefer Verilator --timing if available (runs 1280x720 + engine top ~30x faster than iverilog), else iverilog.
if command -v verilator >/dev/null 2>&1; then
  (
    cd "$OUT" && verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style \
      -Wno-TIMESCALEMOD -Wno-DEFPARAM -Wno-BLKSEQ -Wno-INITIALDLY \
      -I"$PKG/src/rtl_soc/cam" -DEITS_SEQ_MIN \
      --top-module tb_p10_cam720p_top -Mdir obj_cam720p -o cam720p_vl \
      "$HERE/tb_p10_cam720p_top.v" "${files[@]}"
  ) > "$OUT/compile.log" 2>&1
  if (( $? == 0 )); then
    timeout 600 "$OUT/obj_cam720p/cam720p_vl" | tee "$OUT/sim.log"
    rc=$?
    v=$(grep -E '^TB_P10_CAM720P_TOP: ' "$OUT/sim.log" | tail -1)
    echo "$v"
    [[ $rc -eq 0 && $v == TB_P10_CAM720P_TOP:\ PASS* ]]
    exit $?
  else
    echo "NOTE: verilator build failed, falling back to iverilog (see $OUT/compile.log)"
  fi
fi

iverilog -g2012 -Wno-timescale -I"$PKG/src/rtl_soc/cam" -DEITS_SEQ_MIN \
  -s tb_p10_cam720p_top -o "$OUT/cam720p.vvp" "$HERE/tb_p10_cam720p_top.v" "${files[@]}" > "$OUT/compile_iv.log" 2>&1 || {
  cat "$OUT/compile_iv.log"; echo "TB_P10_CAM720P_TOP: FAIL compile"; exit 4;
}
timeout 1200 vvp -n "$OUT/cam720p.vvp" | tee "$OUT/sim.log"
rc=$?
v=$(grep -E '^TB_P10_CAM720P_TOP: ' "$OUT/sim.log" | tail -1)
echo "$v"
[[ $rc -eq 0 && $v == TB_P10_CAM720P_TOP:\ PASS* ]]
