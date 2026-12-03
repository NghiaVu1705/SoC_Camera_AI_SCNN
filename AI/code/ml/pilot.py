"""Root-run bounded FP32 crop pilot. No automatic invocation, resume or export.

Requires a reviewed root approval hash, immutable curation/preprocessing bytes
and explicit per-row allowlist. Existing source labels remain provisional.
Only helmet/OCR crop graphs are supported; this is not full-frame qualification.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import platform
import time

import numpy as np
import PIL
import torch

from .development import ApprovedDevelopment, ApprovedCropDataset, PROJECT_ROOT, collate_crops
from .graphs import FROZEN_GRAPH_SHA256
from .losses import OCR_ALPHABET, OCR_BLANK, PartialTaskLoss
from .model import build_model


def _batches(dataset: ApprovedCropDataset, batch_size: int, indices: list[int]):
    for start in range(0, len(indices), batch_size):
        yield [dataset[index] for index in indices[start:start + batch_size]]


def _greedy_texts(logits: torch.Tensor) -> list[str]:
    tokens = logits.argmax(dim=2).transpose(0, 1).tolist()
    texts = []
    for row in tokens:
        previous = None
        characters = []
        for symbol in row:
            if symbol != previous and symbol != OCR_BLANK:
                characters.append(OCR_ALPHABET[symbol])
            previous = symbol
        texts.append("".join(characters))
    return texts


def _edit_distance(left: str, right: str) -> int:
    previous = list(range(len(right) + 1))
    for row, a in enumerate(left, 1):
        current = [row]
        for column, b in enumerate(right, 1):
            current.append(min(current[-1] + 1, previous[column] + 1,
                               previous[column - 1] + (a != b)))
        previous = current
    return previous[-1]


def _binary_metrics(tp: int, fp: int, fn: int, tn: int) -> dict:
    positives = tp + fn
    return {"TP": tp, "FP": fp, "FN": fn, "TN": tn,
            "positive_target_rows": positives,
            "precision": tp / (tp + fp) if tp + fp else 0.0,
            "recall": tp / positives if positives else None,
            "F1": 2 * tp / (2 * tp + fp + fn) if positives else None,
            "no_positive_ground_truth": positives == 0}


def evaluate_development(model, dataset: ApprovedCropDataset, criterion: PartialTaskLoss,
                         batch_size: int) -> dict:
    if not len(dataset):
        raise ValueError("Explicit approved internal validation cohort is empty")
    model.eval()
    total_loss = 0.0
    total_samples = correct = edits = target_characters = 0
    confusion = [[0] * 3 for _ in range(3)]
    threshold_counts = {"TP": 0, "FP": 0, "FN": 0, "TN": 0}
    rows = []
    with torch.no_grad():
        for crops in _batches(dataset, batch_size, list(range(len(dataset)))):
            images, supervision = collate_crops(crops)
            outputs = model(images).outputs
            loss = criterion(outputs, supervision).total
            if not torch.isfinite(loss) or any(not torch.isfinite(value).all() for value in outputs.values()):
                raise FloatingPointError("Nonfinite development validation output/loss")
            total_loss += float(loss.item()) * len(crops)
            total_samples += len(crops)
            if dataset.graph_id == "helmet_roi96":
                predictions = outputs["logits"][:, :, 0, 0].argmax(dim=1).tolist()
                no_helmet_scores = outputs["logits"][:, :, 0, 0].softmax(dim=1)[:, 1].tolist()
                targets = supervision.classes["logits"].indices.tolist()
                for crop, predicted, target, score in zip(crops, predictions, targets, no_helmet_scores):
                    confusion[target][predicted] += 1
                    correct += int(predicted == target)
                    positive = score >= 0.5
                    key = ("TP" if positive else "FN") if target == 1 else ("FP" if positive else "TN")
                    threshold_counts[key] += 1
                    rows.append({"sample_id": crop.sample.identity.sample_id,
                                 "predicted_class": predicted, "existing_target_class": target,
                                 "no_helmet_softmax_score": score, "no_helmet_threshold_decision": positive,
                                 "provenance": crop.provenance})
            else:
                predictions = _greedy_texts(outputs["ctc_logits_tnc"])
                targets = ["".join(OCR_ALPHABET[symbol] for symbol in sequence.tolist())
                           for sequence in supervision.ctc.sequences]
                for crop, predicted, target in zip(crops, predictions, targets):
                    distance = _edit_distance(predicted, target)
                    edits += distance
                    target_characters += len(target)
                    correct += int(predicted == target)
                    rows.append({"sample_id": crop.sample.identity.sample_id,
                                 "greedy_text": predicted, "existing_target_text": target,
                                 "edit_distance": distance, "provenance": crop.provenance})
    summary = {"role": "internal_validation", "independent_gold": False,
               "annotation_policy": "source_existing_provisional",
               "metric_scope": "approved existing crop targets only; no traffic-system acceptance claim",
               "approved_rows": len(dataset), "evaluated_rows": total_samples,
               "mean_source_target_loss": total_loss / total_samples,
               "source_target_exact_accuracy": correct / total_samples, "rows": rows}
    if dataset.graph_id == "helmet_roi96":
        class_metrics = {}
        for index, name in enumerate(("helmet", "no_helmet")):
            tp = confusion[index][index]
            fn = sum(confusion[index]) - tp
            fp = sum(row[index] for row in confusion) - tp
            class_metrics[name] = _binary_metrics(tp, fp, fn, total_samples - tp - fp - fn)
        summary.update({"confusion_true_by_prediction": confusion,
                        "class_order": ["helmet", "no_helmet", "unverifiable"],
                        "unverifiable_ground_truth_rows": 0,
                        "missing_third_class_coverage": True,
                        "argmax_unverifiable_predictions": sum(row[2] for row in confusion),
                        "source_target_argmax_per_class": class_metrics,
                        "source_target_no_helmet_threshold": {
                            "score": "FP32_softmax_logits_class1", "threshold": 0.5,
                            "threshold_chosen_before_validation": True,
                            "positive_class": "no_helmet", "no_threshold_tuning": True,
                            "class2_predictions_retained_in_denominator": True,
                            **_binary_metrics(threshold_counts["TP"], threshold_counts["FP"],
                                              threshold_counts["FN"], threshold_counts["TN"]),
                        }})
    else:
        summary.update({"character_edit_distance": edits, "target_characters": target_characters,
                        "source_target_character_error_rate": edits / target_characters})
    return summary


def run_bounded_pilot(approved: ApprovedDevelopment, graph_id: str, *, epochs: int,
                      steps: int, batch_size: int, seed: int = 1729,
                      data_order_seed: int = 1733) -> tuple[dict, dict]:
    if graph_id not in approved.enabled_tasks or graph_id not in {"helmet_roi96", "ocr_line32x160"}:
        raise ValueError("Only an explicitly approved helmet/OCR graph may run")
    if type(epochs) is not int or not 1 <= epochs <= approved.max_epochs:
        raise ValueError("Requested epochs exceed the separately approved bounded pilot")
    if type(steps) is not int or not 1 <= steps <= approved.max_steps:
        raise ValueError("Requested optimizer steps exceed the separately approved bounded pilot")
    if type(batch_size) is not int or batch_size < 1:
        raise ValueError("Batch size must be positive")
    train = approved.dataset(graph_id, "internal_train")
    validation = approved.dataset(graph_id, "internal_validation")
    if not len(train) or not len(validation):
        raise ValueError("Both approved internal_train and internal_validation cohorts are required")
    torch.manual_seed(seed)
    model = build_model(graph_id)
    criterion = PartialTaskLoss(graph_id)
    optimizer = torch.optim.AdamW(model.parameters(), lr=0.0003, weight_decay=0.0001)
    before = evaluate_development(model, validation, criterion, batch_size)
    history = []
    optimizer_steps = 0
    seen_training_ids = []
    training_provenance = {}
    started = time.perf_counter()
    for epoch in range(epochs):
        model.train()
        generator = torch.Generator().manual_seed(data_order_seed + epoch)
        order = torch.randperm(len(train), generator=generator).tolist()
        for crops in _batches(train, batch_size, order):
            if optimizer_steps >= steps:
                break
            images, supervision = collate_crops(crops)
            optimizer.zero_grad(set_to_none=True)
            outputs = model(images).outputs
            losses = criterion(outputs, supervision)
            if not torch.isfinite(losses.total):
                raise FloatingPointError("Nonfinite pilot loss")
            losses.total.backward()
            gradients = [parameter.grad for parameter in model.parameters()]
            if any(gradient is None or not torch.isfinite(gradient).all() for gradient in gradients):
                raise FloatingPointError("Missing/nonfinite pilot gradient")
            gradient_norm = torch.nn.utils.clip_grad_norm_(model.parameters(), 1.0, error_if_nonfinite=True)
            optimizer.step()
            optimizer_steps += 1
            ids = [crop.sample.identity.sample_id for crop in crops]
            seen_training_ids.extend(ids)
            training_provenance.update({crop.sample.identity.sample_id: crop.provenance for crop in crops})
            history.append({"epoch": epoch, "optimizer_step": optimizer_steps,
                            "sample_ids": ids, "source_target_loss": float(losses.total.detach().item()),
                            "gradient_norm_before_clip": float(gradient_norm.item()),
                            "components": {key: float(value.detach().item()) for key, value in losses.components.items()},
                            "supervised_elements": losses.supervised_elements})
        if optimizer_steps >= steps:
            break
    after = evaluate_development(model, validation, criterion, batch_size)
    pilot_numeric_status = {**model.numeric_status, "mode": "FP32_BOUNDED_DEVELOPMENT_PILOT",
                            "quality": "trained only on approved provisional crop targets; not qualified"}
    report = {"schema": "EITS_NEXT_BOUNDED_CROP_PILOT_1",
              "status": "DEVELOPMENT_ONLY_NOT_QUALIFIED", "graph_id": graph_id,
              "graph_sha256": FROZEN_GRAPH_SHA256, "numeric_status": pilot_numeric_status,
              "trained_in_this_pilot": True, "model_initialization": "fresh_seeded_no_resume",
              "approval_sha256": approved.approval_sha256,
              "curation_samples_sha256": approved.manifest_sha256,
              "curation_inventory_sha256": approved.inventory_sha256,
              "preprocess_sha256": approved.preprocess_sha256,
              "source_review_evidence": approved.source_review_evidence,
              "seed": seed, "data_order_seed": data_order_seed,
              "optimizer": {"name": "AdamW", "learning_rate": 0.0003, "weight_decay": 0.0001,
                            "gradient_clip_norm": 1.0},
              "requested_epochs": epochs, "requested_optimizer_step_ceiling": steps,
              "actual_optimizer_steps": optimizer_steps, "batch_size": batch_size,
              "approved_training_rows": len(train), "approved_validation_rows": len(validation),
              "training_sample_visits": len(seen_training_ids),
              "unique_training_rows_visited": len(set(seen_training_ids)),
              "training_sample_provenance": training_provenance,
              "internal_validation_before": before, "internal_validation_after": after,
              "step_history": history, "host_training_elapsed_seconds": time.perf_counter() - started,
              "production_export": False, "qualification_F1_latency_power": "NOT_MEASURED",
              "loss_semantics": "existing approved crop labels only; missing task/parent/row labels not inferred",
              "role_mapping": "canonical internal_train consumed as training; internal_validation stays internal",
              "limitations": ["source labels provisional", "no full-frame detection/association/event quality",
                              "no production preprocessing/QAT/native numeric equivalence",
                              "no independent gold/locked target holdout", "no class2helmet labels"]}
    checkpoint = {"kind": "BOUNDED_DEVELOPMENT_FP32_NOT_PRODUCTION", "graph_id": graph_id,
                  "graph_sha256": FROZEN_GRAPH_SHA256, "approval_sha256": approved.approval_sha256,
                  "preprocess_sha256": approved.preprocess_sha256,
                  "actual_optimizer_steps": optimizer_steps, "numeric_status": pilot_numeric_status,
                  "state_dict": model.state_dict()}
    return report, checkpoint


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--approval", type=Path, default=PROJECT_ROOT / "configs/development_approval.json")
    parser.add_argument("--approval-sha256", required=True, help="Root-reviewed immutable approval hash")
    parser.add_argument("--graph", required=True, choices=("helmet_roi96", "ocr_line32x160"))
    parser.add_argument("--output-dir", type=Path, required=True, help="Fresh root-owned evidence directory")
    parser.add_argument("--epochs", type=int, default=3)
    parser.add_argument("--steps", type=int, default=64)
    parser.add_argument("--batch-size", type=int, default=8)
    parser.add_argument("--seed", type=int, default=1729)
    parser.add_argument("--data-order-seed", type=int, default=1733)
    parser.add_argument("--threads", type=int, default=2)
    args = parser.parse_args()
    if args.threads < 1:
        parser.error("--threads must be positive")
    if args.output_dir.exists():
        parser.error("Evidence directory exists; overwrite/resume is forbidden")
    approved = ApprovedDevelopment(args.approval, args.approval_sha256)
    torch.set_num_threads(args.threads)
    torch.use_deterministic_algorithms(True)
    report, checkpoint = run_bounded_pilot(approved, args.graph, epochs=args.epochs, steps=args.steps,
                                          batch_size=args.batch_size, seed=args.seed,
                                          data_order_seed=args.data_order_seed)
    report["host"] = {"python": platform.python_version(), "torch": torch.__version__,
                      "Pillow": PIL.__version__, "numpy": np.__version__,
                      "platform": platform.platform(), "device": "cpu", "threads": args.threads}
    report["source_sha256"] = {path.name: hashlib.sha256(path.read_bytes()).hexdigest()
                               for path in sorted(Path(__file__).parent.glob("*.py"))}
    args.output_dir.mkdir(parents=True, exist_ok=False)
    with (args.output_dir / "pilot_fp32.pt").open("xb") as destination:
        torch.save(checkpoint, destination)
    report["checkpoint_sha256"] = hashlib.sha256((args.output_dir / "pilot_fp32.pt").read_bytes()).hexdigest()
    with (args.output_dir / "pilot.json").open("x", encoding="utf-8") as destination:
        destination.write(json.dumps(report, indent=2, allow_nan=False) + "\n")
    print(json.dumps({"status": report["status"], "graph_id": args.graph,
                      "actual_optimizer_steps": report["actual_optimizer_steps"],
                      "output_dir": str(args.output_dir.resolve()), "production_export": False}))


if __name__ == "__main__":
    main()
