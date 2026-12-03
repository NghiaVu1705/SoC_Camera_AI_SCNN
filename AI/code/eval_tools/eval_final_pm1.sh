#!/bin/bash
# (PM1 copy of eval_final_v2.sh, 05/11) Final coarse measurements of the selected state of a PM1 graph, as the coarse part of
# eval_final.sh: object AP at IoU 0.5 and 0.3 on internal_validation and public_test of public_all_v2 (no size cap),
# plus the cell meter on public_test. Measured once. usage: eval_final_pm1.sh <out dir> <state> <graph> [device]
set -u
OUT=$1; STATE=$2; GRAPH=$3; DEVICE=${4:-mps}
B=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2
C=/Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1
cd /Users/m1/Documents/EyeInTheSky_Next || exit 9
mkdir -p "$OUT"
ev() { .venv/bin/python -B -m software.public_data.evaluate_public --device "$DEVICE" --graph "$GRAPH" "$@"; }
for split in internal_validation public_test; do for iou in 0.5 0.3; do
  [ -f "$OUT/coarse_objects_${split}_iou${iou}.json" ] || ev --task perception_coarse --objects --iou $iou --built $B --split $split \
    --cache-dir $C --state "$STATE" --out "$OUT/coarse_objects_${split}_iou${iou}.json" >/dev/null 2>"$OUT/coarse_${split}_${iou}.err"
done; done
[ -f "$OUT/coarse_public_test_cells.json" ] || ev --task perception_coarse --built $B --split public_test --cache-dir $C \
  --state "$STATE" --out "$OUT/coarse_public_test_cells.json" >/dev/null 2>"$OUT/coarse_cells.err"
ls "$OUT"
