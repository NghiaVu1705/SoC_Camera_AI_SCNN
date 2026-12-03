#!/bin/bash
# (v2 copy, 04/11: --graph perception_coarse_dev_v2) Decision suite for one coarse state: object-level AP on 600 dev images (IoU 0.5 / 0.3, over-cap GT ignored) and
# tracking on HELMET dev clips 31-32 and VNTraffic (dev half reported; detect once, then the built-in pipelines). Usage: eval_coarse.sh <state> <label> [device]
set -u
STATE=$1; LABEL=$2; DEVICE=${3:-mps}
T=/Users/m1/Documents/EITS-train-public-20261101
B=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v3
C=/Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1
OUT=$T/eval/coarse_v2_suite/$LABEL
mkdir -p "$OUT"
cd /Users/m1/Documents/EyeInTheSky_Next || exit 9
for iou in 0.5 0.3; do
  [ -f "$OUT/objects_dev600_iou$iou.json" ] || .venv/bin/python -B -m software.public_data.evaluate_public --device "$DEVICE" \
    --task perception_coarse --objects --iou $iou --built $B --split internal_validation --limit 600 --cache-dir $C \
    --coarse-max-box vehicle=256,rider=224,head=96 --graph perception_coarse_dev_v2 --state "$STATE" --out "$OUT/objects_dev600_iou$iou.json" > /dev/null 2>> "$OUT/err.log"
done
[ -f "$OUT/detections/helmet_31.json" ] || .venv/bin/python -B -m software.public_data.tracking_eval detect-helmet --graph perception_coarse_dev_v2 \
  --coarse "$STATE" --clips 31,32 --device "$DEVICE" --out "$OUT/detections" 2>> "$OUT/err.log"
[ -f "$OUT/detections/vntraffic.json" ] || .venv/bin/python -B -m software.public_data.tracking_eval detect-vntraffic --graph perception_coarse_dev_v2 \
  --coarse "$STATE" --device "$DEVICE" --out "$OUT/detections" 2>> "$OUT/err.log"
[ -f "$OUT/tracking_dev.json" ] || .venv/bin/python -B -m software.public_data.tracking_eval compare --detections "$OUT/detections" \
  --out "$OUT/tracking_dev.json" > /dev/null 2>> "$OUT/err.log"
/usr/bin/python3 - "$OUT" <<'PY'
import json, sys, os
out = sys.argv[1]
row = {}
for iou in ("0.5", "0.3"):
    d = json.load(open(os.path.join(out, f"objects_dev600_iou{iou}.json")))
    for cat in ("vehicle", "head", "rider"):
        a = d["objects"][cat]["all"]
        row[f"{cat}_AP{iou}"] = None if a["ap"] is None else round(a["ap"], 4)
    v = d["objects"]["vehicle"]["by_dataset"]
    row[f"vehicle_AP{iou}_by_dataset"] = {k: round(b["ap"], 3) for k, b in v.items() if b["ap"] is not None}
t = json.load(open(os.path.join(out, "tracking_dev.json")))
row["helmet_dev_mota"] = {name: round(r["dev_clips_31_32"]["mota"], 3) for name, r in t["helmet"].items()}
row["helmet_dev_recall_precision"] = {name: (round(r["dev_clips_31_32"]["recall"], 3), round(r["dev_clips_31_32"]["precision"], 3)) for name, r in t["helmet"].items()}
if "vntraffic" in t:
    row["vntraffic_dev_mota"] = {name: round(r["dev_frames_0_249"]["mota"], 3) for name, r in t["vntraffic"].items()}
    row["vntraffic_dev_recall_precision"] = {name: (round(r["dev_frames_0_249"]["recall"], 3), round(r["dev_frames_0_249"]["precision"], 3)) for name, r in t["vntraffic"].items()}
print(json.dumps(row))
json.dump(row, open(os.path.join(out, "summary.json"), "w"), indent=1)
PY
