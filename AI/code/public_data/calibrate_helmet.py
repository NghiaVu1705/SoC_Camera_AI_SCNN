r"""Decision calibration of the helmet graph: one additive bias on the no_helmet logit, chosen on a DEV set.

The helmet graph decides by arg-max over (helmet, no_helmet, unverifiable). A domain whose crops differ from training
can shift the right decision point; a single bias on the no_helmet logit moves it without retraining. The bias is chosen
on the dev rows of the HF datasets only (``--datasets``; macro F1 of helmet/no_helmet); their public test rows and the
rc3 dev (the local rc3 adapter, as for train_public --data rc3) are measured as independent checks. The bias is folded
into the final layer's bias of a new state file, so every later consumer (evaluator, demo) uses the calibrated rule;
the report next to it pins the source state, the built directory and the membership of every set.

    .venv/bin/python -B -m software.public_data.calibrate_helmet --state <best.pt> --built <public dir> --out <new state.pt>
"""
from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
from pathlib import Path

import numpy as np
import torch

from software.ml.preprocess import canonical_sha256
from software.ml.scnn_dataset import collate_samples
from software.training.dev_model import build_dev_model

from .dataset import PublicDataset
from .train_public import load_state

GRID = np.round(np.arange(-4.0, 4.01, 0.1), 2)


def logits_and_labels(model, items) -> tuple[np.ndarray, np.ndarray]:
    logits, labels = [], []
    with torch.no_grad():
        for start in range(0, len(items), 64):
            batch = [items[i] for i in range(start, min(start + 64, len(items)))]
            images, supervision = collate_samples(batch)
            out = model(images).outputs["logits"].reshape(len(batch), -1).float()
            (target,) = supervision.classes.values()
            keep = target.valid.reshape(-1).numpy().astype(bool)          # unsupervised rows carry no label
            logits.append(out.numpy()[keep])
            labels.append(target.indices.reshape(-1).numpy()[keep])
    return np.concatenate(logits), np.concatenate(labels)


def macro_f1(logits: np.ndarray, labels: np.ndarray, bias: float) -> tuple[float, float, float]:
    predicted = np.argmax(logits + np.array([0.0, bias, 0.0]), axis=1)
    f1s = []
    for cls in (0, 1):
        tp = int(np.sum((predicted == cls) & (labels == cls)))
        fp = int(np.sum((predicted == cls) & (labels != cls)))
        fn = int(np.sum((predicted != cls) & (labels == cls)))
        f1s.append(2 * tp / (2 * tp + fp + fn) if tp + fp + fn else 0.0)
    return (f1s[0] + f1s[1]) / 2, f1s[0], f1s[1]


HF_DATASETS = ("hf_alirahman08_helmet", "hf_alirahman08_helmet_license_plate")


class Selected:
    """The rows of one role of a built directory whose dataset is in ``datasets`` (indexable like the dataset)."""

    def __init__(self, data: PublicDataset, datasets: tuple[str, ...]) -> None:
        self.data, self.index = data, [i for i, row in enumerate(data.records) if row["dataset"] in datasets]
        self.by_dataset = dict(sorted(Counter(data.records[i]["dataset"] for i in self.index).items()))
        self.membership_sha256 = canonical_sha256([data.records[i]["sample_id"] for i in self.index])

    def __len__(self) -> int:
        return len(self.index)

    def __getitem__(self, k: int):
        return self.data[self.index[k]]


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--state", type=Path, required=True)
    parser.add_argument("--built", type=Path, required=True)
    parser.add_argument("--datasets", default=",".join(HF_DATASETS),
                        help="datasets of the built directory that form the dev (bias choice) and test (check) sets")
    parser.add_argument("--out", type=Path, required=True, help="new state file (.pt); the report is written next to it")
    args = parser.parse_args()
    report_path = args.out.with_suffix(".json")
    if args.out.suffix != ".pt":
        raise SystemExit("--out must be a .pt file (the report takes the .json name next to it)")
    if args.out.exists() or report_path.exists() or not args.out.parent.is_dir():
        raise SystemExit("--out or its .json report exists, or the directory is missing; nothing is overwritten")
    datasets = tuple(name.strip() for name in args.datasets.split(",") if name.strip())
    model = build_dev_model("helmet_roi96_dev_v1")
    load_state(model, args.state)
    model.eval()
    dev = PublicDataset(args.built, "helmet_roi96", "internal_validation")
    sets = {"dev": Selected(dev, datasets),
            "test": Selected(PublicDataset(args.built, "helmet_roi96", "public_test"), datasets)}
    for name, data in sets.items():
        missing = sorted(set(datasets) - set(data.by_dataset)) if name == "dev" else []
        if missing or not len(data):
            raise SystemExit(f"--datasets without {name} rows in {args.built}: {missing or list(datasets)}")
    from software.ml.scnn_dataset import ScnnDataset
    from .train_public import RC3_CONFIG, RC3_CONFIG_SHA256, REPO
    rc3 = ScnnDataset(REPO, RC3_CONFIG, RC3_CONFIG_SHA256, graph_id="helmet_roi96", split="internal_validation")
    scored = {name: logits_and_labels(model, data) for name, data in sets.items()}
    scored["rc3_dev"] = logits_and_labels(model, rc3)
    table = {name: {str(b): macro_f1(*scored[name], float(b)) for b in GRID} for name in scored}
    best = max(GRID, key=lambda b: (table["dev"][str(b)][0], -abs(b)))
    state = torch.load(args.state, map_location="cpu", weights_only=True)
    state = state.get("model_state", state)
    final_bias = [key for key, value in state.items() if key.endswith("bias") and value.ndim == 1 and value.numel() == 3]
    if len(final_bias) != 1:
        raise SystemExit(f"Cannot identify the final 3-class bias: {final_bias}")
    state[final_bias[0]] = state[final_bias[0]].clone()
    state[final_bias[0]][1] += float(best)
    torch.save(state, args.out)
    report = {"schema": "EITS_PUBLIC_HELMET_CALIBRATION_2", "source_state": str(args.state),
              "source_sha256": hashlib.sha256(args.state.read_bytes()).hexdigest(), "chosen_on": "dev",
              "data": {"built": str(dev.built_dir), "config_file_sha256": dev.config_file_sha256,
                       "records_sha256": dev.config["records"]["sha256"], "splits_sha256": dev.config["splits"]["sha256"],
                       "datasets": list(datasets),
                       "sets": {name: {"role": data.data.split, "rows_by_dataset": data.by_dataset,
                                       "membership_sha256": data.membership_sha256} for name, data in sets.items()},
                       "rc3_dev": {"config": str(RC3_CONFIG), "config_sha256": RC3_CONFIG_SHA256}},
              "no_helmet_bias": float(best), "folded_into": final_bias[0],
              "out_sha256": hashlib.sha256(args.out.read_bytes()).hexdigest(),
              "at_bias_0": {name: table[name]["0.0"] for name in table},
              "at_chosen_bias": {name: table[name][str(best)] for name in table},
              "n": {name: int(len(scored[name][1])) for name in scored},
              "scope": "decision calibration chosen on the dev rows of --datasets; the test rows and the rc3 dev are "
                       "checks; closes no gate"}
    report_path.write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")
    print(json.dumps(report, indent=1, sort_keys=True))


if __name__ == "__main__":
    main()
