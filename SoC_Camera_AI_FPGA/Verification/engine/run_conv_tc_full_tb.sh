#!/bin/zsh
# P6-01b (VC-01b): Full conv_tile_controller TB runner (18 phases, 4 profiles, RQ <= 7, real records from gen_p10_records.py)
set -u
HERE=${0:a:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
OUT=${1:?usage: run_conv_tc_full_tb.sh <OUTDIR>}
mkdir -p "$OUT/gen/hex" "$OUT/vec" || exit 2

for t in iverilog vvp python3 timeout; do
  (( $+commands[$t] )) || { echo "BLOCKED: missing $t"; exit 3; }
done

python3 -B "$ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py" --repo-root "$ROOT" \
  --out "$OUT/gen/program.bundle" --map "$OUT/gen/program.map.json" --hex-dir "$OUT/gen/hex" \
  > "$OUT/gen_program.log" 2>&1 || { echo "TB_P10_CONV_TC_FULL: FAIL program gen"; exit 1; }

python3 -B "$ROOT/src/rtl_p10/tools/gen_p10_records.py" --repo-root "$ROOT" \
  --program-bundle "$OUT/gen/program.bundle" \
  --out "$OUT/gen/records.bundle" --map "$OUT/gen/records.map.json" \
  --hex-dir "$OUT/gen/hex" --commands-hex "$OUT/gen/hex" --check \
  > "$OUT/gen_records.log" 2>&1 || { echo "TB_P10_CONV_TC_FULL: FAIL record gen"; exit 1; }

python3 - "$OUT/gen" "$OUT/vec" <<'PY'
import json, os, sys
gen_dir, vec_dir = sys.argv[1], sys.argv[2]
rmap = json.load(open(os.path.join(gen_dir, "records.map.json")))
nodes = {n["node"]: n for n in rmap["nodes"]}
idx_lines = open(os.path.join(gen_dir, "hex", "cmds_index.hex")).read().splitlines()
cmds = open(os.path.join(gen_dir, "hex", "cmds_cmd.hex")).read().splitlines()

picks = {}
for i, h in enumerate(idx_lines):
    v = int(h, 16)
    node = v & 0xffff
    if node not in nodes:
        continue
    m = nodes[node]["model"]
    cv = int(cmds[i], 16)
    kind = (cv >> 1860) & 3
    fmt = (cv >> (2221 + 225)) & 3
    tot_pix = (cv >> (2221 + 216)) & 0xff
    key = (m, kind, fmt)
    if key not in picks:
        picks[key] = (i, node, tot_pix)

# Choose 8 commands covering all 4 models (coarse, helmet, plate, ocr),
# all 4 profiles (DENSE=0, DW=1, STEM=2, OCR=3), and quant(fmt=0) + non-quant HEAD(fmt=1)
targets = [
    ("coarse", 2, 0),  # STEM
    ("coarse", 0, 0),  # DENSE quant
    ("helmet", 2, 0),  # STEM
    ("helmet", 0, 1),  # HEAD non-quant
    ("plate",  1, 0),  # DW
    ("plate",  0, 0),  # DENSE quant
    ("ocr",    3, 0),  # OCR 1x5/1x16
    ("ocr",    0, 1),  # OCR HEAD non-quant
]
sel_cmds = []
sel_info = []
for m, kind, fmt in targets:
    i, node, tpix = picks[(m, kind, fmt)]
    sel_cmds.append(cmds[i])
    sel_info.append(f"{node:08x}{kind:08x}{fmt:08x}{tpix:08x}".rjust(64, "0"))
    print(f"PICK model={m} kind={kind} fmt={fmt} cmd_idx={i} node={node} pix={tpix}")

open(os.path.join(vec_dir, "sel_cmds.hex"), "w").write("\n".join(sel_cmds) + "\n")
open(os.path.join(vec_dir, "sel_info.hex"), "w").write("\n".join(sel_info) + "\n")
PY

VVP="$OUT/tb_conv_tc_full.vvp"
iverilog -g2012 -Wall -Wno-timescale -s tb_p10_conv_tile_controller_full -o "$VVP" \
  "$HERE/tb_p10_conv_tile_controller_full.v" \
  "$ROOT/src/rtl_canonical/eits_conv_tile_controller.v" \
  "$ROOT/src/rtl_p10/eits_p10_conv_tile_controller.v" > "$OUT/compile.log" 2>&1 || {
    cat "$OUT/compile.log"; echo "TB_P10_CONV_TC_FULL: FAIL compile"; exit 4;
}

timeout 300 vvp -n "$VVP" +VECDIR="$OUT/vec" | tee "$OUT/sim.log"
rc=$?
verdict=$(grep -E '^TB_P10_CONV_TC_FULL: ' "$OUT/sim.log" | tail -1)
echo "$verdict"
[[ $rc -eq 0 && $verdict == TB_P10_CONV_TC_FULL:\ PASS* ]]
