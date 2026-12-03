#!/bin/bash
# (v2 copy, 03/11: --graph perception_coarse_dev_v2) Fit of a coarse state on the 512 train images of the feasibility probe (same subset rule as --train-limit 512):
# object AP at IoU 0.5 with over-cap boxes ignored (what the probe trained on) and without the cap.
# usage: eval_fit512.sh <state> <label>
set -u
STATE=$1; LABEL=$2
T=/Users/m1/Documents/EITS-train-public-20261101
B=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v3
C=/Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1
OUT=$T/eval/fit512_v2/$LABEL; mkdir -p "$OUT"
cd /Users/m1/Documents/EyeInTheSky_Next || exit 9
[ -f "$OUT/train512_cap_iou0.5.json" ] || .venv/bin/python -B -m software.public_data.evaluate_public --device mps --task perception_coarse \
  --objects --iou 0.5 --built $B --split internal_train --limit 512 --cache-dir $C --coarse-max-box vehicle=256,rider=224,head=96 \
  --graph perception_coarse_dev_v2 --state "$STATE" --out "$OUT/train512_cap_iou0.5.json" > /dev/null 2>> "$OUT/err.log"
[ -f "$OUT/train512_nocap_iou0.5.json" ] || .venv/bin/python -B -m software.public_data.evaluate_public --device mps --task perception_coarse \
  --objects --iou 0.5 --built $B --split internal_train --limit 512 --cache-dir $C \
  --graph perception_coarse_dev_v2 --state "$STATE" --out "$OUT/train512_nocap_iou0.5.json" > /dev/null 2>> "$OUT/err.log"
/usr/bin/python3 - "$OUT" <<'PY'
import json, os, sys
out = sys.argv[1]
row = {}
for name in ("train512_cap_iou0.5", "train512_nocap_iou0.5"):
    d = json.load(open(os.path.join(out, name + ".json")))
    a = d["objects"]["vehicle"]["all"]
    row[name] = {"vehicle_ap": None if a["ap"] is None else round(a["ap"], 4), "n_gt": a["n_gt_exhaustive"],
                 "best_f1": max((v["f1"] or 0) for v in a["sweep"].values())}
print(json.dumps(row)); json.dump(row, open(os.path.join(out, "summary.json"), "w"), indent=1)
PY
