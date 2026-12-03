"""Per-size diagnosis of the coarse vehicle head: centre-cell box IoU, objectness and decoder recall by GT long side.
Usage: python -B coarse_size_diag.py <state> <built> <split> <limit> <out.json>   (run from the repo root)"""
import json, sys
from collections import defaultdict
from pathlib import Path
import numpy as np, torch
from software.public_data.dataset import PublicDataset
from software.public_data.decode import decode_category, iou
from software.public_data.encoders import EncodeError
from software.public_data.evaluate_public import _batch
from software.public_data.render import letterbox_geometry
from software.public_data.train_public import GRAPH, load_state
from software.training.dev_model import build_dev_model
from software.training.evaluate import run_window

state, built, split, limit, out = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], int(sys.argv[4]), Path(sys.argv[5])
EDGES = (0, 16, 32, 48, 64, 96, 128, 192, 256, 1e9)
data = PublicDataset(built, "perception_coarse", split, cache_dir="/Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1",
                     max_items=limit)
model = build_dev_model(GRAPH["perception_coarse"]); load_state(model, state); model.eval().to("mps")
rows = defaultdict(lambda: {"n": 0, "iou": [], "obj": [], "w_ratio": [], "h_ratio": [], "hit05": 0, "hit03": 0})
with torch.no_grad():
    for index in range(len(data)):
        row = data.records[index]
        if row["annotation"]["coverage"].get("vehicle") != "exhaustive":
            continue
        try:
            item = data[index]
        except EncodeError:
            continue
        (outputs,) = run_window(model, "perception_coarse", [_batch("perception_coarse", [item], "mps")], bptt=False)
        t = outputs["vehicle_head"][0].float().cpu()
        width, height = row["image"]["width"], row["image"]["height"]
        rw, rh, left, top = letterbox_geometry(width, height)
        sx, sy = rw / width, rh / height
        dets = decode_category(outputs, "vehicle", threshold=0.05)
        taken05, taken03 = set(), set()
        gts = []
        for e in row["annotation"]["entities"]:
            if e["category"] != "vehicle" or e.get("ignore"):
                continue
            b = [left + e["bbox"][0] * sx, top + e["bbox"][1] * sy, left + e["bbox"][2] * sx, top + e["bbox"][3] * sy]
            if b[2] - b[0] < 2 or b[3] - b[1] < 2:
                continue
            gts.append(b)
        for k, b in enumerate(gts):
            side = max(b[2] - b[0], b[3] - b[1])
            bucket = next(f"{EDGES[i]}-{EDGES[i+1]:g}" for i in range(len(EDGES) - 1) if EDGES[i] <= side < EDGES[i + 1])
            r = rows[bucket]; r["n"] += 1
            cx, cy = (b[0] + b[2]) / 2, (b[1] + b[3]) / 2
            col, rr = min(79, max(0, int(cx // 8))), min(47, max(0, int(cy // 8)))
            pcx, pcy = (col + float(t[4, rr, col])) * 8, (rr + float(t[5, rr, col])) * 8
            pw, ph = max(1.0, float(t[2, rr, col]) * 8), max(1.0, float(t[3, rr, col]) * 8)
            r["iou"].append(iou([pcx - pw / 2, pcy - ph / 2, pcx + pw / 2, pcy + ph / 2], b))
            r["obj"].append(float(torch.sigmoid(t[0, rr, col])))
            r["w_ratio"].append(pw / (b[2] - b[0])); r["h_ratio"].append(ph / (b[3] - b[1]))
        for thr, taken, key in ((0.5, taken05, "hit05"), (0.3, taken03, "hit03")):
            for d in dets:
                best, bi = None, thr
                for k, b in enumerate(gts):
                    o = iou(d["bbox"], b)
                    if k not in taken and o >= bi:
                        best, bi = k, o
                if best is not None:
                    taken.add(best)
            for k in taken:
                b = gts[k]; side = max(b[2] - b[0], b[3] - b[1])
                bucket = next(f"{EDGES[i]}-{EDGES[i+1]:g}" for i in range(len(EDGES) - 1) if EDGES[i] <= side < EDGES[i + 1])
                rows[bucket][key] += 1
order = [f"{EDGES[i]}-{EDGES[i+1]:g}" for i in range(len(EDGES) - 1)]
report = {}
total = sum(rows[b]["n"] for b in order)
for b in order:
    r = rows[b]
    if not r["n"]:
        continue
    report[b] = {"n": r["n"], "share": round(r["n"] / total, 3), "centre_iou_median": round(float(np.median(r["iou"])), 3),
                 "centre_iou_ge_0.5": round(float(np.mean(np.array(r["iou"]) >= 0.5)), 3),
                 "objectness_median": round(float(np.median(r["obj"])), 3),
                 "w_ratio_median": round(float(np.median(r["w_ratio"])), 3), "h_ratio_median": round(float(np.median(r["h_ratio"])), 3),
                 "decoder_recall_iou0.5_floor0.05": round(r["hit05"] / r["n"], 3), "decoder_recall_iou0.3": round(r["hit03"] / r["n"], 3)}
out.write_text(json.dumps({"state": str(state), "split": split, "limit": limit, "n_gt": total, "by_long_side_px": report}, indent=1))
for b, v in report.items():
    print(b, v)
