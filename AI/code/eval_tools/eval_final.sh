#!/bin/bash
# Final measurements of the chosen dev weights (CPU unless DEVICE is set). No gate, no training.
# usage: eval_final.sh <out dir> <coarse state> <helmet state> <plate state> <ocr state> [coarse threshold]
set -u
OUT=$1; COARSE=$2; HELMET=$3; PLATE=$4; OCR=$5
DEVICE=${DEVICE:-cpu}
B=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v2
C=/Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1
cd /Users/m1/Documents/EyeInTheSky_Next || exit 9
mkdir -p "$OUT"
ev() { .venv/bin/python -B -m software.public_data.evaluate_public --device "$DEVICE" "$@"; }
( ev --task helmet_roi96 --built $B --split public_test --state "$HELMET" --out "$OUT/helmet_public_test.json" >/dev/null 2>"$OUT/helmet1.err"
  ev --task helmet_roi96 --rc3-dev --state "$HELMET" --out "$OUT/helmet_rc3_dev.json" >/dev/null 2>"$OUT/helmet2.err"; echo helmet ) &
( ev --task ocr_line32x160 --built $B --split public_test --state "$OCR" --out "$OUT/ocr_public_test.json" >/dev/null 2>"$OUT/ocr1.err"
  ev --task ocr_line32x160 --rc3-dev --state "$OCR" --out "$OUT/ocr_rc3_dev.json" >/dev/null 2>"$OUT/ocr2.err"; echo ocr ) &
( ev --task plate_roi128x192 --built $B --split public_test --state "$PLATE" --out "$OUT/plate_public_test_meter.json" >/dev/null 2>"$OUT/plate1.err"
  ev --task plate_roi128x192 --built $B --split public_test --state "$PLATE" --e2e-ocr "$OCR" --out "$OUT/plate_ocr_public_test_e2e.json" >/dev/null 2>"$OUT/plate2.err"; echo plate ) &
( for split in internal_validation public_test; do for iou in 0.5 0.3; do
    ev --task perception_coarse --objects --iou $iou --built $B --split $split --cache-dir $C --state "$COARSE" --out "$OUT/coarse_objects_${split}_iou${iou}.json" >/dev/null 2>"$OUT/coarse_${split}_${iou}.err"
  done; done
  ev --task perception_coarse --built $B --split public_test --cache-dir $C --state "$COARSE" --out "$OUT/coarse_public_test_cells.json" >/dev/null 2>"$OUT/coarse_cells.err"; echo coarse ) &
wait
ls "$OUT"
