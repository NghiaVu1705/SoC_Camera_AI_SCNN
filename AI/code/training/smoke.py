"""Short synthetic training runs, one per task: proof that the loop runs, not a quality claim.

    python -B -m software.training.smoke --out <NEW_DIR_OUTSIDE_REPO>

Trains each DevGraphModel for a few hundred steps on seeded synthetic data
(``software.training.synthetic``) and writes, per task, the loss curve, the dev
metrics history, the checkpoints with their sha256 sidecars and a JSON summary
for all tasks. The output directory must not exist and must lie outside the
repository. Nothing here is product training: no real data, weights or flags
are touched, and the numbers say nothing about real imagery.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass, field
import json
from pathlib import Path
import time
from typing import Any

import torch

from .augment import build_policy
from .data import TrainingSource
from .dev_model import build_dev_model
from .evaluate import PRIMARY_METRICS
from .loop import ROOT, TrainConfig, TrainResult, train
from .synthetic import make_synthetic

SEED = 1729
SCOPE = "SYNTHETIC_SMOKE_NOT_A_QUALITY_MEASUREMENT"


@dataclass(frozen=True)
class SmokePlan:
    graph_id: str
    train_size: int
    dev_size: int
    steps: int
    eval_every: int
    learning_rate: float
    options: dict[str, Any] = field(default_factory=dict)


PLANS = {
    "helmet_roi96": SmokePlan("helmet_roi96_dev_v1", 256, 48, 150, 50, 1e-3),
    "ocr_line32x160": SmokePlan("ocr_line32x160_dev_v1", 512, 48, 400, 100, 2e-3, {"alphabet": "0123456789"}),
    "plate_roi128x192": SmokePlan("plate_roi128x192_dev_v1", 512, 48, 300, 75, 2e-3,
                                  {"negative_keep_fraction": 0.1, "empty_every": 8}),
    "perception_coarse": SmokePlan("perception_coarse_dev_v1", 96, 24, 150, 30, 2e-3, {"negative_keep_fraction": 0.01}),
}
QUICK_PLANS = {
    "helmet_roi96": SmokePlan("helmet_roi96_dev_v1", 16, 8, 3, 3, 1e-3),
    "ocr_line32x160": SmokePlan("ocr_line32x160_dev_v1", 16, 8, 3, 3, 2e-3, {"alphabet": "0123456789"}),
    "plate_roi128x192": SmokePlan("plate_roi128x192_dev_v1", 8, 4, 3, 3, 2e-3, {"negative_keep_fraction": 0.1}),
    "perception_coarse": SmokePlan("perception_coarse_dev_v1", 4, 4, 2, 2, 1e-3, {"negative_keep_fraction": 0.05}),
}


def _mean(values: list[float]) -> float:
    return sum(values) / len(values)


def _task_summary(task: str, plan: SmokePlan, result: TrainResult, seconds: float,
                  model: torch.nn.Module) -> dict[str, Any]:
    losses = [row["loss"] for row in result.train_history]
    metric, mode = PRIMARY_METRICS[task]
    dev = result.dev_history
    return {
        "task": task, "graph_id": model.graph_id, "graph_sha256": model.graph_sha256, "status": result.status,
        "stop_detail": result.stop_detail, "steps": result.global_step, "seconds": round(seconds, 2),
        "loss": {"first": losses[0], "last": losses[-1], "mean_first5": _mean(losses[:5]),
                 "mean_last5": _mean(losses[-5:])},
        "primary_dev_metric": {"name": metric, "mode": mode, "first": dev[0]["report"]["metrics"][metric],
                               "last": dev[-1]["report"]["metrics"][metric]},
        "dev_first": dev[0]["report"]["metrics"], "dev_last": dev[-1]["report"]["metrics"],
        "dev_label_provenance": dev[-1]["report"]["label_provenance"],
        "dev_label_provenance_detail": dev[-1]["report"]["label_provenance_detail"],
        "train_label_provenance": result.train_label_provenance,
        "best": None if result.best is None else {"step": result.best["step"], "checkpoint": result.best["checkpoint"]},
        "best_error": result.best_error, "checkpoints": result.checkpoints,
        "masked_bce_channels": result.masked_bce_channels, "bce_audit": result.bce_audit,
        "plan": {"train_size": plan.train_size, "dev_size": plan.dev_size, "learning_rate": plan.learning_rate,
                 "options": plan.options},
        "files": {"loss_curve": f"{task}/loss_curve.json", "dev_history": f"{task}/dev_history.jsonl",
                  "train_log": f"{task}/train_log.jsonl"}}


def run_smoke(out_dir: Path | str, *, quick: bool = False, tasks: tuple[str, ...] | None = None) -> dict[str, Any]:
    """Run the synthetic smoke training for ``tasks`` (default all four) into a new directory."""
    out = Path(out_dir).resolve()
    if out == ROOT or ROOT in out.parents:
        raise ValueError("The smoke output directory must lie outside the repository")
    plans = QUICK_PLANS if quick else PLANS
    selected = tuple(tasks or plans)
    if not set(selected) <= set(plans):
        raise ValueError(f"Unknown task in {selected}")
    out.mkdir(parents=True, exist_ok=False)
    summaries = {}
    for task in selected:
        plan = plans[task]
        torch.manual_seed(SEED)
        model = build_dev_model(plan.graph_id)
        train_source = TrainingSource(make_synthetic(task, "train", size=plan.train_size, seed=1, **plan.options),
                                      task=task, split="train", augment=build_policy(task))
        dev_source = TrainingSource(make_synthetic(task, "dev", size=plan.dev_size, seed=2, **plan.options),
                                    task=task, split="dev")
        config = TrainConfig.from_pilot(task, max_steps=plan.steps, eval_every=plan.eval_every,
                                        learning_rate=plan.learning_rate)
        started = time.perf_counter()
        result = train(model, train_source, dev_source, config, out / task)
        summaries[task] = _task_summary(task, plan, result, time.perf_counter() - started, model)
        curve = [{k: row[k] for k in ("step", "loss", "grad_norm", "lr")} for row in result.train_history]
        (out / task / "loss_curve.json").write_text(
            json.dumps({"task": task, "scope": SCOPE, "steps": curve}, indent=1, allow_nan=False))
    summary = {"scope": SCOPE, "quick": quick, "seed": SEED, "torch": torch.__version__,
               "training_authorized": False, "dataset_ready_claim": False, "product_weights": False,
               "tasks": summaries}
    (out / "summary.json").write_text(json.dumps(summary, indent=1, sort_keys=True, allow_nan=False))
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    parser.add_argument("--out", type=Path, required=True, help="new directory outside the repository")
    parser.add_argument("--quick", action="store_true", help="3-step run, for wiring checks")
    parser.add_argument("--tasks", nargs="+", choices=sorted(PLANS), help="subset of tasks (default: all)")
    args = parser.parse_args()
    try:
        summary = run_smoke(args.out, quick=args.quick, tasks=tuple(args.tasks) if args.tasks else None)
    except (FileExistsError, ValueError) as error:
        parser.error(str(error))
    for task, row in summary["tasks"].items():
        metric = row["primary_dev_metric"]
        loss = row["loss"]
        print(f"{task}: {row['status']} steps={row['steps']} loss {loss['first']:.4f} -> {loss['last']:.4f} "
              f"{metric['name']} {metric['first']} -> {metric['last']} ({SCOPE})")
    print(f"summary: {args.out / 'summary.json'}")


if __name__ == "__main__":
    main()
