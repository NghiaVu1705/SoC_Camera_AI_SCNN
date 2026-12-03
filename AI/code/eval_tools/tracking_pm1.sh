#!/bin/bash
# (PM1 copy of tracking_v2.sh, 05/11) Tracking on the detections of one state of a PM1 graph: detect the HELMET test clips
# 34-39 (dev clips 31-32 and VNTraffic come from eval_coarse_pm1.sh), choose pipeline parameters on dev only (14 grid parts of 8 settings, the
# r5 rule: best mean dev MOTA with recall >= 0.10 on HELMET dev and VNTraffic dev), then measure with compare.
# usage: tracking_pm1.sh <state> <suite label> <out dir> <graph>
set -u
STATE=$1; LABEL=$2; TR=$3; GRAPH=$4
T=/Users/m1/Documents/EITS-train-public-20261101
D=$T/eval/coarse_pm1_suite/$LABEL/detections
cd /Users/m1/Documents/EyeInTheSky_Next || exit 9
mkdir -p "$TR/grids" "$TR/tune"
[ -f "$D/helmet_31.json" ] && [ -f "$D/vntraffic.json" ] || { echo "dev detections missing in $D"; exit 2; }
[ -f "$D/helmet_39.json" ] || .venv/bin/python -B -m software.public_data.tracking_eval detect-helmet --graph "$GRAPH" \
  --coarse "$STATE" --clips 34-39 --device mps --out "$D" 2>> "$TR/detect_test.err" || exit 3
/usr/bin/python3 - "$TR" <<'PY'
import json, sys
from pathlib import Path
tr = Path(sys.argv[1])
for high in (0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8):
    for low in (None, 0.1):
        grid = {"high": [high], "low": [low], "nms": [0.4], "agnostic": [True], "max_gap": [0.5, 1.0], "iou_min": [0.2],
                "min_hits": [3, 5], "min_observed": [3], "min_height_frac": [0.0, 0.03], "moto_vote": [0.4]}
        (tr / "grids" / f"h{high}_l{low}.json").write_text(json.dumps(grid) + "\n")
PY
ls "$TR/grids" | sed 's/\.json$//' | xargs -P 7 -I{} sh -c '[ -f "$0/tune/{}.json" ] || .venv/bin/python -B -m software.public_data.tracking_eval tune --vntraffic --detections "$1" --grid "$0/grids/{}.json" --out "$0/tune/{}.json" > "$0/tune/{}.log" 2>&1' "$TR" "$D"
/usr/bin/python3 - "$TR" <<'PY'
import json, sys
from pathlib import Path
tr = Path(sys.argv[1])
rows = []
for path in sorted((tr / "tune").glob("*.json")):
    r = json.loads(path.read_text())
    assert len(r["top"]) == r["evaluated"], f"{path.name}: top list truncated"
    rows += r["top"]
for t in rows:
    t["recall_helmet_dev"] = t["dev"]["helmet_dev_clips"]["recall"]
    t["recall_vn_dev"] = t["dev"]["vntraffic_dev_frames_0_249"]["recall"]
best = max(rows, key=lambda t: t["objective"])
eligible = [t for t in rows if t["recall_helmet_dev"] >= 0.10 and t["recall_vn_dev"] >= 0.10]
best_r5 = max(eligible, key=lambda t: t["objective"]) if eligible else None
slim = lambda t: None if t is None else {"params": t["params"], "objective": t["objective"], "dev": t["dev"]}
report = {"rule_r5": "max mean(HELMET dev MOTA, VNTraffic dev MOTA) with recall >= 0.10 on both dev sets",
          "combinations": len(rows), "eligible_under_r5_rule": len(eligible), "unconstrained": slim(best), "r5_rule": slim(best_r5),
          "scope": "dev-only selection; the test is measured afterwards with compare; closes no gate"}
(tr / "selection.json").write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")
pipes = {"pm1__unconstrained": best["params"]}
if best_r5 is not None:
    pipes["pm1__r5_rule"] = best_r5["params"]
(tr / "pipelines.json").write_text(json.dumps(pipes, indent=1, sort_keys=True) + "\n")
print(json.dumps({k: report[k] for k in ("combinations", "eligible_under_r5_rule")}),
      "r5:", None if best_r5 is None else (best_r5["params"], round(best_r5["objective"], 3)))
PY
[ -f "$TR/tracking_final.json" ] || .venv/bin/python -B -m software.public_data.tracking_eval compare --detections "$D" \
  --pipelines "$TR/pipelines.json" --out "$TR/tracking_final.json" > "$TR/compare.log" 2> "$TR/compare.err"
/usr/bin/python3 - "$TR" <<'PY'
import json, sys
from pathlib import Path
d = json.loads((Path(sys.argv[1]) / "tracking_final.json").read_text())
for name, r in d["helmet"].items():
    print("HELMET", name, {split: {k: round(v, 3) for k, v in m.items() if k in ("mota", "recall", "precision", "idsw_per_gt_track")}
                          for split, m in r.items() if isinstance(m, dict)})
for name, r in d.get("vntraffic", {}).items():
    print("VNTraffic", name, {split: {k: round(v, 3) for k, v in m.items() if k in ("mota", "recall", "precision", "idsw_per_gt_track")}
                             for split, m in r.items() if isinstance(m, dict)})
PY
