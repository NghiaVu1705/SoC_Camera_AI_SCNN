#!/bin/bash
# Helmet selection metrics of one state: HF dev (internal_validation of v6, per dataset) and the rc3 dev.
# usage: eval_helmet_sel.sh <state> <label>
set -u
STATE=$1; LABEL=$2
T=/Users/m1/Documents/EITS-train-public-20261101
B=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v6
OUT=$T/eval/helmet_sel/$LABEL; mkdir -p "$OUT"
cd /Users/m1/Documents/EyeInTheSky_Next || exit 9
[ -f "$OUT/dev_v6.json" ] || .venv/bin/python -B -m software.public_data.evaluate_public --task helmet_roi96 --built $B \
  --split internal_validation --state "$STATE" --out "$OUT/dev_v6.json" > /dev/null 2>> "$OUT/err.log"
[ -f "$OUT/rc3_dev.json" ] || .venv/bin/python -B -m software.public_data.evaluate_public --task helmet_roi96 --rc3-dev \
  --state "$STATE" --out "$OUT/rc3_dev.json" > /dev/null 2>> "$OUT/err.log"
/usr/bin/python3 - "$OUT" <<'PY'
import json, os, sys
out = sys.argv[1]
def macro(m):
    f = [m["per_class"][c]["f1"] for c in ("helmet", "no_helmet")]
    return None if None in f else round(sum(f) / 2, 4)
dev = json.load(open(os.path.join(out, "dev_v6.json"))); rc3 = json.load(open(os.path.join(out, "rc3_dev.json")))
cm = [[0] * 3 for _ in range(3)]
for name in ("hf_alirahman08_helmet", "hf_alirahman08_helmet_license_plate"):
    m = dev["metrics_by_dataset"][name]["confusion_matrix"]
    cm = [[cm[i][j] + m[i][j] for j in range(3)] for i in range(3)]
tp_h, fp_h, fn_h = cm[0][0], cm[1][0] + cm[2][0], cm[0][1] + cm[0][2]
tp_n, fp_n, fn_n = cm[1][1], cm[0][1] + cm[2][1], cm[1][0] + cm[1][2]
f1 = lambda tp, fp, fn: 2 * tp / (2 * tp + fp + fn) if tp + fp + fn else 0.0
row = {"hf_dev_accuracy": round((cm[0][0] + cm[1][1]) / max(1, sum(map(sum, cm[:2]))), 4),
       "hf_dev_macro_f1": round((f1(tp_h, fp_h, fn_h) + f1(tp_n, fp_n, fn_n)) / 2, 4), "hf_dev_confusion": cm,
       "rc3_dev_accuracy": round(rc3["metrics"]["accuracy"], 4), "rc3_dev_macro_f1": macro(rc3["metrics"]),
       "extra_dev_macro_f1": {k: macro(v) for k, v in dev["metrics_by_dataset"].items() if not k.startswith("hf_")}}
print(json.dumps(row)); json.dump(row, open(os.path.join(out, "summary.json"), "w"), indent=1)
PY
