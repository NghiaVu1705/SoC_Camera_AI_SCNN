"""Checkpoints as plain tensors and Python types, with integrity sidecar and dev-only selection.

A checkpoint is one ``torch.save`` file loadable with ``weights_only=True``: model,
optimiser and scheduler state, global step / epoch / position in epoch, the RNG
states (torch CPU, Python ``random``, NumPy), the config hash and config, the
graph sha256, the data manifest hash and the metric history. The file is written
to a temporary name, fsynced and published with a hard link, so it appears
atomically and an existing checkpoint is never overwritten. A sidecar
``<file>.sha256.json`` records the file's sha256 and size; ``load_checkpoint``
verifies it before unpickling.

``select_best_checkpoint`` chooses among DEV reports only and refuses any history
that contains a test report: tuning on test is a protocol error, not a warning. Only
finite metric values compete (NaN and infinities are skipped), and when the caller
names the expected DEV data (``expected_data_manifest_sha256``) every report must
have been measured on exactly that data, not merely carry the label "dev".
"""
from __future__ import annotations

import hashlib
import json
import math
import os
from pathlib import Path
import random
from typing import Any, Mapping, Sequence
import uuid

import numpy as np
import torch
from torch import nn

CHECKPOINT_SCHEMA = "EITS_SCNN_TRAIN_CHECKPOINT_1"
SIDECAR_SCHEMA = "EITS_SCNN_CHECKPOINT_SIDECAR_1"
SIDECAR_SUFFIX = ".sha256.json"


class CheckpointError(RuntimeError):
    """Base class of checkpoint failures."""


class CheckpointExistsError(CheckpointError, FileExistsError):
    """Refusal to overwrite an existing checkpoint or sidecar."""


class CheckpointIntegrityError(CheckpointError):
    """The file does not match its sidecar, schema or the model it is restored into."""


class SelectionError(ValueError):
    """No admissible dev report to select from."""


class SelectionOnTestError(SelectionError):
    """A test report reached checkpoint selection."""


def capture_rng() -> dict[str, Any]:
    """RNG states as tensors and plain types (NumPy arrays are not weights_only-loadable)."""
    version, state, gauss_next = random.getstate()
    kind, keys, position, has_gauss, cached = np.random.get_state()
    return {"torch_cpu": torch.get_rng_state(),
            "python": {"version": version, "state": list(state), "gauss_next": gauss_next},
            "numpy": {"kind": kind, "keys": torch.from_numpy(keys.astype(np.int64)), "pos": int(position),
                      "has_gauss": int(has_gauss), "cached_gaussian": float(cached)}}


def restore_rng(snapshot: Mapping[str, Any]) -> None:
    torch.set_rng_state(snapshot["torch_cpu"])
    python, numpy = snapshot["python"], snapshot["numpy"]
    random.setstate((python["version"], tuple(python["state"]), python["gauss_next"]))
    np.random.set_state((numpy["kind"], numpy["keys"].numpy().astype(np.uint32), numpy["pos"],
                         numpy["has_gauss"], numpy["cached_gaussian"]))


def _cpu(value: Any) -> Any:
    if isinstance(value, torch.Tensor):
        return value.detach().cpu().clone()
    if isinstance(value, dict):
        return {key: _cpu(item) for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return type(value)(_cpu(item) for item in value)
    return value


def _sha256_file(path: Path) -> tuple[str, int]:
    digest, size = hashlib.sha256(), 0
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
            size += len(chunk)
    return digest.hexdigest(), size


def _publish(temporary: Path, final: Path) -> None:
    """Atomically create ``final`` from a finished temporary file; never replaces anything."""
    try:
        os.link(temporary, final)
    except FileExistsError as error:
        raise CheckpointExistsError(f"Refusing to overwrite {final}") from error
    finally:
        temporary.unlink(missing_ok=True)


def sidecar_path(path: Path | str) -> Path:
    path = Path(path)
    return path.with_name(path.name + SIDECAR_SUFFIX)


def save_checkpoint(path: Path | str, *, model: nn.Module, optimizer: torch.optim.Optimizer,
                    scheduler: Any | None, global_step: int, epoch: int, step_in_epoch: int,
                    config: Mapping[str, Any], config_sha256: str, data_manifest_sha256: str,
                    history: Mapping[str, Any]) -> dict[str, Any]:
    """Write a new checkpoint and its sidecar; returns {"path", "sha256", "bytes"}."""
    path = Path(path)
    sidecar = sidecar_path(path)
    for target in (path, sidecar):
        if target.exists():
            raise CheckpointExistsError(f"Refusing to overwrite {target}")
    payload = {
        "schema": CHECKPOINT_SCHEMA, "graph_id": model.graph_id, "graph_sha256": model.graph_sha256,
        "global_step": int(global_step), "epoch": int(epoch), "step_in_epoch": int(step_in_epoch),
        "config": dict(config), "config_sha256": config_sha256, "data_manifest_sha256": data_manifest_sha256,
        "model_state": {key: value.detach().cpu().clone() for key, value in model.state_dict().items()},
        "optimizer_state": _cpu(optimizer.state_dict()),
        "scheduler_state": None if scheduler is None else _cpu(scheduler.state_dict()),
        "rng": capture_rng(), "history": dict(history)}
    tag = f".{path.name}.{os.getpid()}.{uuid.uuid4().hex}"
    body, side = path.with_name(tag + ".tmp"), path.with_name(tag + ".side.tmp")
    try:
        with open(body, "xb") as handle:
            torch.save(payload, handle)
            handle.flush()
            os.fsync(handle.fileno())
        digest, size = _sha256_file(body)
        meta = {"schema": SIDECAR_SCHEMA, "file": path.name, "sha256": digest, "bytes": size,
                "global_step": int(global_step), "graph_sha256": model.graph_sha256,
                "config_sha256": config_sha256, "data_manifest_sha256": data_manifest_sha256}
        with open(side, "xb") as handle:
            handle.write(json.dumps(meta, sort_keys=True, indent=2, allow_nan=False).encode())
            handle.flush()
            os.fsync(handle.fileno())
        _publish(body, path)
        _publish(side, sidecar)
    finally:
        body.unlink(missing_ok=True)
        side.unlink(missing_ok=True)
    directory = os.open(path.parent, os.O_RDONLY)
    try:
        os.fsync(directory)
    finally:
        os.close(directory)
    return {"path": str(path), "sha256": digest, "bytes": size}


def load_checkpoint(path: Path | str) -> dict[str, Any]:
    """Verify the file against its sidecar, then load it with ``weights_only=True``."""
    path = Path(path)
    meta = json.loads(sidecar_path(path).read_text())
    digest, size = _sha256_file(path)
    if meta.get("schema") != SIDECAR_SCHEMA or digest != meta.get("sha256") or size != meta.get("bytes"):
        raise CheckpointIntegrityError(f"{path.name} does not match its sha256 sidecar")
    payload = torch.load(path, map_location="cpu", weights_only=True)
    if payload.get("schema") != CHECKPOINT_SCHEMA:
        raise CheckpointIntegrityError("Unsupported checkpoint schema")
    return payload


def check_resume_compatibility(payload: Mapping[str, Any], model: nn.Module, scheduler: Any | None) -> None:
    """Refuse a checkpoint of another graph, or one that disagrees with this run on the presence of a scheduler.

    Nothing is restored here, so ``Trainer.fit`` can run it before it decides anything else about a resume, also when the
    stored clock is about to stop the run at once (finding Q-01 of the fourth independent read).
    """
    if payload["graph_sha256"] != model.graph_sha256:
        raise CheckpointIntegrityError("Checkpoint graph sha256 differs from the model")
    if (payload["scheduler_state"] is None) != (scheduler is None):
        raise CheckpointIntegrityError("Checkpoint and run disagree on the presence of a scheduler")


def restore_training_state(payload: Mapping[str, Any], model: nn.Module, optimizer: torch.optim.Optimizer,
                           scheduler: Any | None) -> None:
    """Load model/optimiser/scheduler state; refuse a checkpoint of another graph."""
    check_resume_compatibility(payload, model, scheduler)
    model.load_state_dict(payload["model_state"])
    optimizer.load_state_dict(payload["optimizer_state"])
    if scheduler is not None:
        scheduler.load_state_dict(payload["scheduler_state"])


def _metric(metrics: Mapping[str, Any], path: str) -> float | None:
    """Value at a dotted path such as "entities.vehicle.recall"; None when absent, not a number or not finite."""
    value: Any = metrics
    for part in path.split("."):
        if not isinstance(value, Mapping) or part not in value:
            return None
        value = value[part]
    return value if isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value) else None


def select_best_checkpoint(history: Sequence[Mapping[str, Any]], metric: str, mode: str = "max", *,
                           expected_data_manifest_sha256: str | None = None) -> dict[str, Any]:
    """Best entry by a DEV metric (dotted path into ``report["metrics"]``).

    Entries are ``{"step", "checkpoint", "report"}``. Any test report in
    ``history`` raises ``SelectionOnTestError``. Entries without a saved
    checkpoint or without a finite metric are skipped; ties go to the earliest
    step. With ``expected_data_manifest_sha256`` every report must carry that
    ``data_manifest_sha256``; a "dev" label alone is not trusted.
    """
    if mode not in ("max", "min"):
        raise ValueError("mode must be 'max' or 'min'")
    for entry in history:
        report = entry["report"]
        split = report["split"]
        if split == "test":
            raise SelectionOnTestError("Checkpoint selection must never see a test report")
        if split != "dev":
            raise SelectionError(f"Only dev reports can drive selection; got {split!r}")
        if expected_data_manifest_sha256 is not None and report.get("data_manifest_sha256") != expected_data_manifest_sha256:
            raise SelectionError("A report was not measured on the expected DEV data (data_manifest_sha256 differs)")
    best: Mapping[str, Any] | None = None
    best_value = 0.0
    for entry in sorted(history, key=lambda e: e["step"]):
        value = _metric(entry["report"]["metrics"], metric)
        if entry.get("checkpoint") is None or value is None:
            continue
        if best is None or (value > best_value if mode == "max" else value < best_value):
            best, best_value = entry, value
    if best is None:
        raise SelectionError(f"No dev report with a checkpoint defines the metric {metric!r}")
    return dict(best)
