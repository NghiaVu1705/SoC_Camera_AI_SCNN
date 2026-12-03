"""Read the eval_final.sh outputs and print the targets table (targets fixed at 15:45 before the final measurements).

    python3 summarize_final.py <eval dir> [--json out.json]
"""
import json
import sys
from pathlib import Path

D = Path(sys.argv[1])


def load(name):
    path = D / name
    return json.loads(path.read_text()) if path.exists() else None


rows = []


def target(model, name, value, op, bar, note=""):
    ok = None if value is None else (value >= bar if op == ">=" else value <= bar)
    rows.append({"model": model, "metric": name, "value": value, "target": f"{op} {bar}",
                 "met": ok, "note": note})


h_pub, h_rc3 = load("helmet_public_test.json"), load("helmet_rc3_dev.json")
for label, d in (("HF public test", h_pub), ("rc3 dev (EdgeVision India)", h_rc3)):
    if d:
        m = d.get("metrics", d)
        pc = m["per_class"]
        macro = (pc["helmet"]["f1"] + pc["no_helmet"]["f1"]) / 2
        target("helmet", f"accuracy, {label}", m["accuracy"], ">=", 0.85, f"n={m['n_supervised']}")
        target("helmet", f"macro F1 helmet/no_helmet, {label}", macro, ">=", 0.80,
               f"no_helmet support {pc['no_helmet']['support']}")
o_pub, o_rc3 = load("ocr_public_test.json"), load("ocr_rc3_dev.json")
if o_pub:
    m = o_pub["metrics"]
    target("ocr", "exact match, CCPD public test (true corners)", m["exact_match_rate"], ">=", 0.90, f"n={o_pub['n_items']}")
    target("ocr", "CER, CCPD public test (true corners)", m["character_error_rate"], "<=", 0.05)
if o_rc3:
    m = o_rc3.get("metrics", o_rc3)
    rows.append({"model": "ocr", "metric": "CER, rc3 dev (VN, same-source)", "value": m["character_error_rate"],
                 "target": "reported", "met": None,
                 "note": "two-line plates labelled as one sequence cannot be read by a one-line reader"})
p = load("plate_ocr_public_test_e2e.json")
if p:
    e = p["argmax_corner_error_letterbox_px"]
    target("plate", "median corner error at arg-max cell (192x128 px), CCPD public test", e["median"], "<=", 4.0,
           f"n={p['n_plates']}")
    target("plate", "share within 8 px", e["share_le_8px"], ">=", 0.90)
    if p.get("end_to_end_ocr"):
        rows.append({"model": "plate+ocr", "metric": "end-to-end exact match, CCPD public test",
                     "value": p["end_to_end_ocr"]["exact_match_rate"], "target": "reported", "met": None,
                     "note": f"CER {p['end_to_end_ocr']['character_error_rate']:.3f}"})
c_dev, c_test = load("coarse_objects_internal_validation_iou0.5.json"), load("coarse_objects_public_test_iou0.5.json")
c_test3 = load("coarse_objects_public_test_iou0.3.json")
if c_dev and c_test:
    sweep_dev = c_dev["objects"]["vehicle"]["all"]["sweep"]
    best_t = max(sweep_dev, key=lambda t: sweep_dev[t]["f1"] or 0)
    v = c_test["objects"]["vehicle"]["all"]
    target("coarse", "vehicle AP50, public test", v["ap"], ">=", 0.30, f"n_gt={v['n_gt_exhaustive']}")
    target("coarse", f"vehicle F1 at dev-chosen threshold {best_t}, public test", v["sweep"][best_t]["f1"], ">=", 0.40,
           f"P {v['sweep'][best_t]['precision']}, R {v['sweep'][best_t]['recall']}")
    moto = c_test["objects"]["vehicle"]["motorcycle_flag_on_matched"]
    target("coarse", "motorcycle flag accuracy on matched vehicles", moto["accuracy"], ">=", 0.85)
    for cat in ("head", "rider"):
        a = c_test["objects"][cat]["all"]
        rows.append({"model": "coarse", "metric": f"{cat} AP50, public test", "value": a["ap"], "target": "reported",
                     "met": None, "note": f"n_gt={a['n_gt_exhaustive']}"})
    if c_test3:
        for cat in ("vehicle", "head", "rider"):
            rows.append({"model": "coarse", "metric": f"{cat} AP at IoU 0.3, public test",
                         "value": c_test3["objects"][cat]["all"]["ap"], "target": "reported", "met": None, "note": ""})
for r in rows:
    value = r["value"]
    shown = "-" if value is None else (f"{value:.3f}" if isinstance(value, float) else str(value))
    met = {True: "MET", False: "NOT MET", None: ""}[r["met"]]
    print(f"{r['model']:10s} | {r['metric'][:70]:70s} | {shown:>7s} | {r['target']:9s} | {met:7s} | {r['note']}")
if "--json" in sys.argv:
    Path(sys.argv[sys.argv.index("--json") + 1]).write_text(json.dumps(rows, indent=1) + "\n")
