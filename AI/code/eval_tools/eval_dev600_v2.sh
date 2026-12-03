#!/bin/bash
# (04/11, Direction A full chain) Dev-only monitor of one perception_coarse_dev_v2 state: object AP at IoU 0.5 on the
# 600 dev images of the decision suite (internal_validation of public_all_v3, over-cap GT ignored), on the CPU with few
# threads so a training run on the GPU keeps its pace. Never a test set.  usage: eval_dev600_v2.sh <state> <label>
set -u
STATE=$1; LABEL=$2
T=/Users/m1/Documents/EITS-train-public-20261101
B=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v3
C=/Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1
OUT=$T/eval/coarse_v2_suite/$LABEL; mkdir -p "$OUT"
cd /Users/m1/Documents/EyeInTheSky_Next || exit 9
[ -f "$OUT/objects_dev600_iou0.5.json" ] || OMP_NUM_THREADS=3 .venv/bin/python -B -m software.public_data.evaluate_public \
  --device cpu --task perception_coarse --graph perception_coarse_dev_v2 --objects --iou 0.5 --built $B \
  --split internal_validation --limit 600 --cache-dir $C --coarse-max-box vehicle=256,rider=224,head=96 \
  --state "$STATE" --out "$OUT/objects_dev600_iou0.5.json" > /dev/null 2>> "$OUT/err.log"
/usr/bin/python3 - "$OUT" <<'PY'
import json, os, sys
out = sys.argv[1]
d = json.load(open(os.path.join(out, "objects_dev600_iou0.5.json")))
row = {cat: (None if d["objects"][cat]["all"]["ap"] is None else round(d["objects"][cat]["all"]["ap"], 4)) for cat in ("vehicle", "rider", "head")}
row["vehicle_best_f1"] = max((v["f1"] or 0) for v in d["objects"]["vehicle"]["all"]["sweep"].values())
print(json.dumps(row)); json.dump(row, open(os.path.join(out, "summary_dev600.json"), "w"), indent=1)
PY
