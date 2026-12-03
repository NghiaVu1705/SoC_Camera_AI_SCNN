"""Bounded HOST helpers; no data discovery, admission, download or automatic fit.

Callers supply batches of (FP32 images, encoded targets), exact budgets, model,
optimizer, split/config identities and evaluation thresholds. Unknown coverage
never becomes background here. Checkpoints store tensor state plus JSON
metadata, not a pickled model, and cannot overwrite an existing destination.
"""
from __future__ import annotations

import copy
import hashlib
from itertools import islice
import json
import math
import os
from pathlib import Path
import random
import tempfile

import numpy as np
import torch

from software.ml.tinycnn_detection_metrics import evaluate_annotated_recall
from software.ml.tinycnn_student import CLASSES, INPUT_SHAPE, TinyCNNStudent
from software.ml.tinycnn_student_decode import decode_student
from software.ml.tinycnn_student_targets import student_loss


CHECKPOINT_SCHEMA = "EITS_TINYCNN_STUDENT_HOST_CHECKPOINT_1"
_LOSS_KEYS = ("total", "class", "box", "quality")


def _integer(value, name, minimum=1):
    if isinstance(value, bool) or not isinstance(value, int) or value < minimum:
        raise ValueError(f"{name} must be an integer >= {minimum}")
    return value


def seed_all(seed: int) -> dict:
    """Seed local Python/NumPy/Torch RNGs; do not change backend global flags.

    Same seed does not prove bitwise reproducibility across devices, versions
    or kernels. Data-loader worker/process seeding remains the caller's duty.
    """
    _integer(seed, "seed", 0)
    if seed > 2**32 - 1:
        raise ValueError("seed must be <= 2**32-1")
    random.seed(seed)
    np.random.seed(seed)
    torch.manual_seed(seed)
    return {"seed": seed, "rngs": ["python", "numpy", "torch"],
            "cross_device_bitwise_determinism_claimed": False}


def _model_device(model, device):
    if not isinstance(model, TinyCNNStudent):
        raise TypeError("model must be TinyCNNStudent")
    requested = torch.device(device)
    actual = next(model.parameters()).device
    if actual.type != requested.type or (requested.index is not None and actual.index != requested.index):
        raise ValueError("Move model to device before constructing the optimizer/calling this helper")
    for value in list(model.parameters()) + list(model.buffers()):
        if value.device != actual:
            raise ValueError("All model parameters and buffers must share one device")
        if value.is_floating_point() and not bool(torch.isfinite(value).all()):
            raise FloatingPointError("Model has nonfinite parameters/buffers")
    return actual


def _batch(batch):
    if not isinstance(batch, (tuple, list)) or len(batch) != 2:
        raise ValueError("Each batch must be (images, encoded_targets)")
    images, targets = batch
    if (not isinstance(images, torch.Tensor) or images.ndim != 4 or images.shape[0] <= 0
            or tuple(images.shape[1:]) != INPUT_SHAPE or images.dtype != torch.float32
            or not bool(torch.isfinite(images).all())):
        raise ValueError("Images must be finite nonempty FP32 [N,3,384,640]")
    if not isinstance(targets, (tuple, list)) or len(targets) != len(images):
        raise ValueError("Exactly one encoded target per image is required")
    supervised = 0
    for target in targets:
        if (not isinstance(target, dict) or tuple(target.get("input_hw", ())) != INPUT_SHAPE[1:]
                or set(target.get("levels", {})) != {4, 8}):
            raise ValueError("Use aligned targets returned by encode_targets")
        for stride, level in target["levels"].items():
            height, width = 384 // stride, 640 // stride
            for key, shape in (("class_mask", (4, height, width)),
                               ("quality_mask", (height, width)),
                               ("positive_mask", (height, width))):
                value = level.get(key)
                if not isinstance(value, torch.Tensor) or value.dtype != torch.bool or tuple(value.shape) != shape:
                    raise ValueError("Encoded target masks must have aligned bool shapes")
                supervised += int(value.sum())
    return images, list(targets), supervised


def _loss_numbers(loss):
    result = {}
    for key in _LOSS_KEYS:
        value = loss[key]
        if not isinstance(value, torch.Tensor) or value.ndim != 0 or not bool(torch.isfinite(value)):
            raise FloatingPointError(f"Nonfinite/non-scalar loss: {key}")
        result[key] = float(value.detach().cpu())
    return result


def _means(records):
    return {key: math.fsum(record[key] for record in records) / len(records) if records else None
            for key in _LOSS_KEYS}


def train_steps(model, batches, optimizer, *, max_steps: int, device) -> dict:
    """Consume at most max_steps batches once, without repetition or cycling.

    max_steps counts attempted batches, including fully ignored batches. Such
    batches do not execute forward or optimizer.step, so neither BN statistics
    nor momentum/weight decay silently learn from unknown-only input. Empty
    iterables are errors; short iterables report exhaustion without inventing
    work. Finite loss/gradient/model state is checked before/after every update.
    On a failed step, restore that step's model and optimizer state; earlier
    completed steps remain. Original module modes are restored on all exits.
    Model must already be on device; batches are copied there as needed.
    """
    _integer(max_steps, "max_steps")
    actual_device = _model_device(model, device)
    if not isinstance(optimizer, torch.optim.Optimizer):
        raise TypeError("optimizer must be a Torch optimizer")
    wanted = {id(parameter) for parameter in model.parameters() if parameter.requires_grad}
    supplied = [parameter for group in optimizer.param_groups for parameter in group["params"]]
    if not wanted or len(supplied) != len(wanted) or {id(p) for p in supplied} != wanted:
        raise ValueError("Optimizer must reference exactly the model's trainable parameters once")
    modes = [(module, module.training) for module in model.modules()]
    records, losses, consumed, images_seen, updates = [], [], 0, 0, 0
    try:
        model.train()
        for index, raw_batch in enumerate(islice(iter(batches), max_steps)):
            images, targets, supervised = _batch(raw_batch)
            consumed += 1
            images_seen += len(images)
            if not supervised:
                records.append({"batch_index": index, "images": len(images),
                                "updated": False, "reason": "no_supervised_elements"})
                continue
            model_before = copy.deepcopy(model.state_dict())
            optimizer_before = copy.deepcopy(optimizer.state_dict())
            try:
                optimizer.zero_grad(set_to_none=True)
                loss = student_loss(model(images.to(actual_device)), targets)
                numbers = _loss_numbers(loss)
                loss["total"].backward()
                norm_squared = []
                for name, parameter in model.named_parameters():
                    if not parameter.requires_grad:
                        continue
                    if parameter.grad is None or not bool(torch.isfinite(parameter.grad).all()):
                        raise FloatingPointError(f"Missing/nonfinite gradient: {name}")
                    norm_squared.append(float(parameter.grad.detach().cpu().double().square().sum()))
                grad_norm = math.sqrt(math.fsum(norm_squared))
                if not math.isfinite(grad_norm):
                    raise FloatingPointError("Nonfinite gradient norm")
                optimizer.step()
                _model_device(model, actual_device)
                # Optimizer tensors can fail before a later parameter update.
                for state in optimizer.state.values():
                    for value in state.values():
                        if isinstance(value, torch.Tensor) and value.is_floating_point() and not bool(torch.isfinite(value).all()):
                            raise FloatingPointError("Nonfinite optimizer state")
            except Exception:
                model.load_state_dict(model_before, strict=True)
                optimizer.load_state_dict(optimizer_before)
                optimizer.zero_grad(set_to_none=True)
                raise
            updates += 1
            losses.append(numbers)
            records.append({"batch_index": index, "images": len(images), "updated": True,
                            "loss": numbers, "gradient_l2_norm": grad_norm,
                            "diagnostics": copy.deepcopy(loss["diagnostics"])})
        if not consumed:
            raise ValueError("batches is empty; no training was performed")
    finally:
        for module, mode in modes:
            module.training = mode
    return {"schema": "EITS_STUDENT_TRAIN_STEPS_1", "architecture_id": model.architecture_id,
            "device": str(actual_device), "max_steps": max_steps, "batches_consumed": consumed,
            "steps_completed": updates, "images_seen": images_seen,
            "skipped_unknown_only_batches": consumed - updates,
            "stop_reason": "budget_reached" if consumed == max_steps else "batches_exhausted",
            "loss_mean_per_updated_batch": _means(losses), "records": records,
            "dataset_admission_checked": False, "quality_qualified": False}


def evaluate_batches(model, batches, *, max_batches: int, device, score_threshold: float,
                     nms_iou=.5, max_detections=300, pre_nms_topk=3000,
                     ks=(100, 300), iou_thresholds=(.5, .75)) -> dict:
    """One bounded eval pass: loss and explicitly annotated-object recall.

    Loss means are per-batch (not a falsely weighted whole-corpus objective).
    Recall is measured on predictions after the stated threshold/NMS/caps;
    all cap losses remain reported. Unknown detections are not false positives.
    No accuracy/mAP/precision/F1 claim is inferred, even on complete samples.
    Evaluation never calibrates BN or updates parameters; prior modes return.
    """
    _integer(max_batches, "max_batches")
    actual_device = _model_device(model, device)
    modes = [(module, module.training) for module in model.modules()]
    losses, diagnostics, predictions, truths, decoder_stats, coverage = [], [], [], [], [], []
    consumed = 0
    try:
        model.eval()
        with torch.inference_mode():
            for raw_batch in islice(iter(batches), max_batches):
                images, targets, _ = _batch(raw_batch)
                outputs = model(images.to(actual_device))
                loss = student_loss(outputs, targets)
                losses.append(_loss_numbers(loss))
                diagnostics.append(copy.deepcopy(loss["diagnostics"]))
                decoded = decode_student(outputs, score_threshold=score_threshold,
                                         valid_rects=[t["valid_rect"] for t in targets], nms_iou=nms_iou,
                                         max_detections=max_detections, pre_nms_topk=pre_nms_topk)
                for prediction, target in zip(decoded, targets):
                    predictions.append({key: prediction[key] for key in ("boxes", "labels", "scores")})
                    truths.append({key: target[key].detach().cpu().numpy() for key in ("boxes", "labels")})
                    decoder_stats.append(prediction["stats"])
                    coverage.append(list(target["complete_classes"]))
                consumed += 1
        if not consumed:
            raise ValueError("batches is empty; no evaluation was performed")
    finally:
        for module, mode in modes:
            module.training = mode
    recall = evaluate_annotated_recall(predictions, truths, num_classes=4, class_names=CLASSES,
                                      ks=ks, iou_thresholds=iou_thresholds)
    # The retained generic metric uses raw ranking. This pipeline first decodes
    # and filters, so replace that description rather than claiming no cutoff.
    recall["score_policy"] = "class_sigmoid_times_quality_sigmoid_after_declared_threshold_nms_caps"
    recall["prediction_stage"] = "decoded_filtered_predictions"
    recall["annotation_coverage"] = "explicit_annotations_only_for_this_metric"
    recall["max_returned_predictions_per_image"] = max_detections
    return {"schema": "EITS_STUDENT_EVAL_1", "architecture_id": model.architecture_id,
            "device": str(actual_device), "max_batches": max_batches, "batches_consumed": consumed,
            "images": len(truths), "stop_reason": "budget_reached" if consumed == max_batches else "batches_exhausted",
            "loss_mean_per_batch": _means(losses), "loss_diagnostics": diagnostics,
            "annotated_recall": recall, "complete_classes_per_image": coverage,
            "decoder": {"score_threshold": float(score_threshold), "nms_iou": float(nms_iou),
                        "max_detections": max_detections, "pre_nms_topk": pre_nms_topk},
            "decoder_stats": decoder_stats,
            "images_with_candidate_overflow": sum(bool(row["overflow"]) for row in decoder_stats),
            "quality_qualified": False}


def _json_identity(value, name):
    if not isinstance(value, dict) or not value:
        raise ValueError(f"{name} must be a nonempty JSON object")
    try:
        canonical = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False)
        restored = json.loads(canonical)
    except (TypeError, ValueError) as exc:
        raise ValueError(f"{name} must be finite JSON metadata") from exc
    if restored != value:
        raise ValueError(f"{name} must use JSON-native string keys and values")
    return restored, hashlib.sha256(canonical.encode("utf-8")).hexdigest()


def _model_identity(model):
    if not isinstance(model, TinyCNNStudent):
        raise TypeError("model must be TinyCNNStudent")
    return {"architecture_id": model.architecture_id, "variant": model.variant,
            "fused": model.is_fused, "classes": list(CLASSES), "input_chw": list(INPUT_SHAPE)}


def save_checkpoint(path, model, *, config: dict, manifest_identities: dict, step: int) -> dict:
    """Atomically publish a new tensor checkpoint, never overwrite any path.

    Includes no optimizer/RNG state: loading restores weights and BN buffers,
    not an exact optimizer trajectory. Admission/manifest truth remains the
    caller's responsibility; this helper pins the supplied metadata verbatim.
    """
    _integer(step, "step", 0)
    identity = _model_identity(model)
    _model_device(model, next(model.parameters()).device)
    config, config_hash = _json_identity(config, "config")
    manifests, manifest_hash = _json_identity(manifest_identities, "manifest_identities")
    payload = {"schema": CHECKPOINT_SCHEMA, "model_identity": identity, "step": step,
               "config": config, "config_sha256": config_hash,
               "manifest_identities": manifests, "manifest_identities_sha256": manifest_hash,
               "state_dict": {key: value.detach().cpu().contiguous().clone()
                              for key, value in model.state_dict().items()}}
    destination = Path(path)
    destination.parent.mkdir(parents=True, exist_ok=True)
    # Exclusive hard-link publication handles both races and dangling symlinks.
    temporary = None
    try:
        with tempfile.NamedTemporaryFile(dir=destination.parent, prefix=".student-checkpoint-", delete=False) as stream:
            temporary = Path(stream.name)
            torch.save(payload, stream)
            stream.flush()
            os.fsync(stream.fileno())
        os.link(temporary, destination)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)
    return {key: value for key, value in payload.items() if key != "state_dict"} | {
        "path": str(destination.resolve()), "sha256": hashlib.sha256(destination.read_bytes()).hexdigest(),
        "optimizer_state_saved": False}


def load_checkpoint(path, model, *, expected_config: dict, expected_manifest_identities: dict) -> dict:
    """Load with weights_only=True after strict metadata/tensor preflight.

    No model mutation happens on mismatch. Loading does not change train/eval
    mode. Caller supplies the intended fused/unfused variant explicitly.
    """
    identity = _model_identity(model)
    config, config_hash = _json_identity(expected_config, "expected_config")
    manifests, manifest_hash = _json_identity(expected_manifest_identities, "expected_manifest_identities")
    payload = torch.load(path, map_location="cpu", weights_only=True)
    keys = {"schema", "model_identity", "step", "config", "config_sha256",
            "manifest_identities", "manifest_identities_sha256", "state_dict"}
    if not isinstance(payload, dict) or set(payload) != keys or payload["schema"] != CHECKPOINT_SCHEMA:
        raise ValueError("Unsupported student checkpoint schema/keys")
    _integer(payload["step"], "checkpoint step", 0)
    if (payload["model_identity"] != identity or payload["config"] != config
            or payload["config_sha256"] != config_hash or payload["manifest_identities"] != manifests
            or payload["manifest_identities_sha256"] != manifest_hash):
        raise ValueError("Checkpoint model/config/manifest identity mismatch")
    state = payload["state_dict"]
    expected = model.state_dict()
    if not isinstance(state, dict) or set(state) != set(expected):
        raise ValueError("Checkpoint state_dict keys mismatch")
    for name, value in state.items():
        if (not isinstance(value, torch.Tensor) or value.shape != expected[name].shape
                or value.dtype != expected[name].dtype or value.layout != torch.strided
                or (value.is_floating_point() and not bool(torch.isfinite(value).all()))):
            raise ValueError(f"Invalid checkpoint tensor: {name}")
    model.load_state_dict(state, strict=True)
    return {key: value for key, value in payload.items() if key != "state_dict"} | {
        "weights_loaded": True, "optimizer_state_loaded": False}
