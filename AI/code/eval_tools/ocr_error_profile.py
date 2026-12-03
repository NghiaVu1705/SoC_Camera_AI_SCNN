"""Aggregate OCR error profile on one role of one public dataset (no plate string is printed or written).
usage: ocr_error_profile.py <state> <built> <split> <dataset> <out.json>"""
import json, sys
from collections import Counter
from pathlib import Path
import torch
from software.ml.losses import OCR_ALPHABET
from software.ml.scnn_dataset import collate_samples
from software.public_data.dataset import PublicDataset
from software.public_data.train_public import GRAPH, load_state
from software.training.dev_model import build_dev_model
from software.training.evaluate import greedy_ctc_decode
state, built, split, dataset, out = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], sys.argv[4], Path(sys.argv[5])
data = PublicDataset(built, "ocr_line32x160", split)
keep = [i for i, r in enumerate(data.records) if r["dataset"] == dataset]
model = build_dev_model(GRAPH["ocr_line32x160"]); load_state(model, state); model.eval()

def align(a, b):
    n, m = len(a), len(b)
    d = [[0] * (m + 1) for _ in range(n + 1)]
    for i in range(n + 1): d[i][0] = i
    for j in range(m + 1): d[0][j] = j
    for i in range(1, n + 1):
        for j in range(1, m + 1):
            d[i][j] = min(d[i-1][j] + 1, d[i][j-1] + 1, d[i-1][j-1] + (a[i-1] != b[j-1]))
    ops, i, j = [], n, m
    while i or j:
        if i and j and d[i][j] == d[i-1][j-1] + (a[i-1] != b[j-1]):
            ops.append(("ok" if a[i-1] == b[j-1] else "sub", i - 1, a[i-1], b[j-1])); i, j = i - 1, j - 1
        elif i and d[i][j] == d[i-1][j] + 1:
            ops.append(("del", i - 1, a[i-1], None)); i -= 1
        else:
            ops.append(("ins", i, None, b[j-1])); j -= 1
    return ops[::-1]

kinds, per_pos, per_pos_n, conf, lens, exact = Counter(), Counter(), Counter(), Counter(), Counter(), 0
with torch.no_grad():
    for start in range(0, len(keep), 64):
        items = [data[i] for i in keep[start:start + 64]]
        images, sup = collate_samples(items)
        logits = model(images).outputs["ctc_logits_tnc"]            # T, N, C
        for k in range(logits.shape[1]):
            pred = "".join(OCR_ALPHABET[c] for c in greedy_ctc_decode(logits[:, k, :]))
            truth = "".join(OCR_ALPHABET[int(c)] for c in sup.ctc.sequences[k].tolist())
            exact += pred == truth
            lens[len(pred) - len(truth)] += 1
            for op, pos, t, p in align(truth, pred):
                if op != "ins":
                    per_pos_n[pos] += 1
                kinds[op] += 1
                if op != "ok":
                    per_pos[pos] += 1
                if op == "sub":
                    conf[f"{t}->{p}"] += 1
n = len(keep)
report = {"state": str(state), "split": split, "dataset": dataset, "n": n, "exact": round(exact / n, 4),
          "ops": dict(kinds), "length_delta": dict(sorted(lens.items())),
          "error_rate_by_truth_position": {p: round(per_pos[p] / per_pos_n[p], 4) for p in sorted(per_pos_n)},
          "top_substitutions": conf.most_common(15)}
out.write_text(json.dumps(report, indent=1)); print(json.dumps(report))
