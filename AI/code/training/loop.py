"""Seeded, resumable training loop for the four SCNN development graphs.

It trains any ``nn.Module`` with the call signature of
``software.training.dev_model.DevGraphModel`` (``model(x)`` for ROI graphs;
``model(x, state=..., frame=...)`` returning ``ForwardResult`` for the coarse
graph) that also exposes ``graph_id`` and ``graph_sha256``, so a QAT model can
replace the FP32 one. AdamW with the defaults of ``configs/model_training.json``,
gradient clipping, optional linear warm-up, gradient accumulation, a data order
and augmentation that are pure functions of (seed, epoch, position), periodic
DEV evaluation and one checkpoint per evaluation.

Coarse windows. The coarse graph is stateful, so one optimiser unit is a window
of ``sequence_frames`` (default 2) contiguous frames: the first frame is a cold
start (``state=None``), the second receives the state committed by the first.
By default gradients flow through that link (``commit(detach=False)``, truncated
BPTT over the window): the LIF thresholds and the P4 projections can only learn
a temporal effect if the second frame's loss reaches the first frame's state.
The graph is dropped at the window end and the next window starts cold, which
bounds memory to two frames, is the contiguous two-frame contract of
``configs/model_training.json`` ("detach at reviewed sequence boundary") and is
what makes resume exact (no hidden state crosses a checkpoint). Set
``bptt_through_state=False`` for ``commit(detach=True)``.

Safeguards: a non-finite loss, gradient norm or parameter stops the run and is
reported (never skipped); a micro-batch group without supervised elements makes
no optimiser step and is reported; BCE channels supervised with one polarity
only are refused (or masked on request) before training; test sources are
refused; real data is refused unless ``configs/model_training.json`` holds the JSON
literal ``training_authorized: true`` (it does not). Real data means every source whose
dataset's type does not derive from ``SyntheticDataset`` (decided by ``type()``, see ``software.training.data``).
On real data the loop also requires: train and dev from one adapter with no shared sample or
group; the FP32 ``DevGraphModel`` (a QAT model is refused until QAT is authorised, DEC-10);
``max_steps`` within the tightest pilot cap; ``batch_size`` within the pilot batch of the task
and no gradient accumulation; the stop conditions below; and every owner approval that the
config sets (``approved_*`` fields are checked against the dataset in use when present).
What the gates of ``Trainer.__init__`` looked at is remembered by identity: ``fit()`` raises
``AdmissionChanged`` when the model, a source or the config was replaced afterwards (an
attribute rebound inside a source is not noticed: process discipline).

Stop conditions (pilot contract, decided 2026-10-24). Besides the non-finite stop:

* wall-clock cap ``max_seconds``: checked after every optimiser step; when it is reached
  while work remains, the loop evaluates DEV once, writes a checkpoint and stops with
  ``stopped_time_cap`` (that last evaluation lies outside the cap and is bounded by one DEV
  pass). The cap is not a hard interrupt: the worst overshoot is one optimiser step plus that
  one DEV pass (both bounded on real data by the pilot batch size), plus the train-label audit
  (at most ``audit_max_items`` = 512 images) that every ``fit()`` runs before its first step, a
  resume below the cap included (finding Q-11). The clock is cumulative over
  resumes: when a cap is set, every checkpoint stores the cumulative seconds read right before the
  file is written, i.e. after that evaluation's DEV pass (it lags only by the time of writing the
  file), and a resumed ``fit()`` continues from them. A run that stops on the cap therefore leaves a
  last checkpoint holding at least the cap, and resuming a checkpoint whose stored clock already
  reaches the cap while work remains stops at once with ``stopped_time_cap``, before reading any data
  or taking a step. On real data a checkpoint without the stored clock is refused (the cumulative cap
  could not be proved); a synthetic run starts from 0. A cap reached on the final step does not turn
  a finished run into a stopped one.
* divergence ``divergence_factor``: see ``divergence_check``; evaluated at every DEV
  evaluation, stops with ``stopped_diverged``.

On REAL data both are mandatory and may not be looser than the pilot contract
(``PILOT_MAX_SECONDS`` per model, ``PILOT_DIVERGENCE_FACTOR``, ``PILOT_DIVERGENCE_EVALUATIONS``);
a run may stop earlier, never later. ``divergence_baseline_steps`` must equal
``PILOT_DIVERGENCE_BASELINE_STEPS`` and ``eval_every`` may not exceed ``PILOT_EVAL_EVERY_MAX``,
because those two define the baseline and the windows of the criterion (any other value would
weaken or switch it off). Synthetic runs may leave them unset. None of these fields changes the
training trajectory, so a resume may change them.
"""
from __future__ import annotations

from collections import Counter
from dataclasses import asdict, dataclass, field
import hashlib
import json
import math
from pathlib import Path
import random
import time
from typing import Any

import numpy as np
import torch
from torch import Tensor, nn

from software.ml.preprocess import canonical_sha256

from .checkpoint import (CheckpointIntegrityError, SelectionError, check_resume_compatibility, load_checkpoint, restore_rng,
                         restore_training_state, save_checkpoint, select_best_checkpoint)
from .data import SplitError, TrainingSource, build_sampler, check_real_pair, stable_seed
from .dev_model import DevGraphModel
from .evaluate import PRIMARY_METRICS, evaluate, run_window
from .losses import (TASK_HEADS, TASKS, bce_channel_counts, build_loss, mask_bce_channels,
                     positive_only_channels, supervision_to)

ROOT = Path(__file__).resolve().parents[2]
PILOT_CONFIG_PATH = ROOT / "configs/model_training.json"
# Fields that do not change the training trajectory, so a resume may change them.
_NOT_IN_IDENTITY = ("max_steps", "eval_every", "eval_batch_size", "eval_at_start", "device",
                    "selection_metric", "selection_mode",
                    "max_seconds", "divergence_factor", "divergence_baseline_steps", "divergence_evaluations")
# Limits of the pilot contract for REAL data (calibration_b09/dossier_v3/training_contract_proposal.json, Q13):
# per-model wall-clock cap (two pilot models, so the 3600 s total is the sum), divergence tolerance and streak.
PILOT_MAX_SECONDS = 1800.0
PILOT_DIVERGENCE_FACTOR = 10.0
PILOT_DIVERGENCE_EVALUATIONS = 3
PILOT_DIVERGENCE_BASELINE_STEPS = 10   # the baseline is the mean loss of the first 10 supervised steps
PILOT_EVAL_EVERY_MAX = 16              # DEV evaluation, hence divergence window, at least every 16 steps
_now = time.monotonic  # module-level so that tests can replace the clock


class TrainingNotAuthorized(RuntimeError):
    """Real data was requested while the pilot config keeps training_authorized false."""


class StopConditionsError(RuntimeError):
    """Real data was requested without explicit stop conditions, or with ones looser than the pilot contract."""


class AdmissionChanged(RuntimeError):
    """The model, a source or the config of a Trainer was replaced after the gates of ``__init__`` had looked at them."""


class PilotScopeError(RuntimeError):
    """Real data was requested outside the pilot scope: a model other than FP32, or a batch beyond the pilot budget."""


class PositiveOnlyBceError(RuntimeError):
    """A BCE channel is supervised with one polarity only, so its objective is degenerate."""


class _NonFinite(Exception):
    """Internal: a non-finite quantity stopped the run."""


@dataclass(frozen=True)
class TrainConfig:
    task: str
    max_steps: int
    eval_every: int
    batch_size: int
    seed: int = 1729
    data_order_seed: int = 1733
    accumulation_steps: int = 1
    sequence_frames: int = 2
    bptt_through_state: bool = True
    learning_rate: float = 3e-4
    weight_decay: float = 1e-4
    grad_clip_norm: float = 1.0
    warmup_steps: int = 0
    bce_weight: float = 1.0
    regression_weight: float = 1.0
    class_weight: float = 1.0
    ctc_weight: float = 1.0
    positive_only_bce: str = "refuse"
    audit_max_items: int = 512
    eval_batch_size: int = 8
    objectness_threshold: float = 0.5
    eval_at_start: bool = True
    device: str = "cpu"
    selection_metric: str | None = None
    selection_mode: str | None = None
    max_seconds: float | None = None
    divergence_factor: float | None = None
    divergence_baseline_steps: int = 10
    divergence_evaluations: int = 3

    def __post_init__(self) -> None:
        if self.task not in TASKS:
            raise ValueError(f"Unknown task: {self.task}")
        if min(self.max_steps, self.eval_every, self.batch_size, self.accumulation_steps,
               self.sequence_frames, self.eval_batch_size, self.audit_max_items) < 1 or self.warmup_steps < 0:
            raise ValueError("Step counts and batch sizes must be positive")
        if self.positive_only_bce not in ("refuse", "mask"):
            raise ValueError("positive_only_bce must be 'refuse' or 'mask'")
        if self.max_seconds is not None and not (math.isfinite(self.max_seconds) and self.max_seconds > 0):
            raise ValueError("max_seconds must be a positive finite number of seconds")
        if self.divergence_factor is not None and not (math.isfinite(self.divergence_factor) and self.divergence_factor > 1.0):
            raise ValueError("divergence_factor must be a finite number above 1")
        if self.divergence_baseline_steps < 1 or self.divergence_evaluations < 1:
            raise ValueError("divergence_baseline_steps and divergence_evaluations must be at least 1")
        if self.task == "perception_coarse" and self.batch_size != 1:
            raise ValueError("The stateful coarse graph runs exactly one camera frame per forward")

    @classmethod
    def from_pilot(cls, task: str, *, max_steps: int, eval_every: int, path: Path | str = PILOT_CONFIG_PATH,
                   **overrides: Any) -> TrainConfig:
        """Defaults from ``configs/model_training.json``; every field stays overridable."""
        document = json.loads(Path(path).read_bytes())      # bytes, like pilot_gate(): a BOM or UTF-16 from an editor is read by all readers or none (Q-13)
        pilot = document["pilot"]
        if (document.get("schema") != "EITS_NEXT_ML_DEVELOPMENT_PILOT_1" or pilot["optimizer"] != "AdamW"
                or pilot["early_stop_on_nonfinite"] is not True):
            raise ValueError("Unsupported pilot config")
        entry, weights = pilot["tasks"][task], pilot["loss_weights"]
        values = {"task": task, "max_steps": max_steps, "eval_every": eval_every,
                  "seed": document["reproducibility"]["seed"],
                  "data_order_seed": document["reproducibility"]["data_order_seed"],
                  "batch_size": entry["batch_size"], "sequence_frames": entry.get("sequence_frames", 2),
                  "learning_rate": pilot["learning_rate"], "weight_decay": pilot["weight_decay"],
                  "grad_clip_norm": pilot["gradient_clip_norm"], "bce_weight": weights["bce"],
                  "regression_weight": weights["regression"], "class_weight": weights["class"],
                  "ctc_weight": weights["ctc"]}
        return cls(**{**values, **overrides})

    def identity(self) -> dict[str, Any]:
        """Fields that define the training trajectory (what a resume must not change)."""
        return {k: v for k, v in asdict(self).items() if k not in _NOT_IN_IDENTITY}

    def selection(self) -> tuple[str, str]:
        default_metric, default_mode = PRIMARY_METRICS[self.task]
        return self.selection_metric or default_metric, self.selection_mode or default_mode


def resolve_device(name: str) -> torch.device:
    """'cpu' (default), 'mps' (must be available) or 'auto' (mps when available, else cpu)."""
    if name == "auto":
        name = "mps" if torch.backends.mps.is_available() else "cpu"
    if name == "mps" and not torch.backends.mps.is_available():
        raise RuntimeError("MPS requested but not available")
    if name not in ("cpu", "mps"):
        raise ValueError(f"Unsupported device: {name}")
    return torch.device(name)


def pilot_gate(path: Path | str = PILOT_CONFIG_PATH) -> dict[str, Any]:
    """Authorisation, step cap and the owner's data approvals of the pilot config (read only, never changed here).

    ``training_authorized`` and the ``approved_*`` fields are returned raw: the Trainer accepts only the JSON literal
    ``true`` and checks every approval that is set. ``max_steps`` is the tightest of ``optimizer_steps_per_task_max`` and
    ``epochs_max * steps_per_epoch_max``, so lowering any of the three caps in the config binds the loop. ``config_sha256`` is
    the SHA-256 of the exact bytes that were parsed here.
    """
    raw = Path(path).read_bytes()
    document = json.loads(raw)
    pilot, gates = document["pilot"], document["approval_gates"]
    caps = (pilot["optimizer_steps_per_task_max"], pilot["epochs_max"], pilot["steps_per_epoch_max"])
    if any(type(cap) is not int or cap < 1 for cap in caps):
        raise ValueError("Malformed pilot caps in the config: positive integers required")
    return {"training_authorized": gates["training_authorized"], "max_steps": min(caps[0], caps[1] * caps[2]),
            "config_sha256": hashlib.sha256(raw).hexdigest(),
            "approved_split_manifest_sha256": gates.get("approved_split_manifest_sha256"),
            "approved_annotation_manifest_sha256": gates.get("approved_annotation_manifest_sha256"),
            "approved_development_group_ids": gates.get("approved_development_group_ids")}


def pilot_task_limits(task: str, path: Path | str = PILOT_CONFIG_PATH) -> dict[str, int]:
    """Per-task pilot budget of the config: the micro-batch size that real data may not exceed."""
    batch = json.loads(Path(path).read_bytes())["pilot"]["tasks"][task]["batch_size"]
    if type(batch) is not int or batch < 1:
        raise ValueError("Malformed pilot batch size in the config: a positive integer is required")
    return {"batch_size": batch}


def _code_sha256() -> dict[str, str]:
    """SHA-256 of every module of this package as it is on disk when a Trainer is built (which code applied the guards)."""
    package = Path(__file__).resolve().parent
    return {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in sorted(package.glob("*.py"))}


def divergence_check(train_history: list[dict[str, Any]], evaluation_steps: list[int], *, factor: float,
                     baseline_steps: int, evaluations: int) -> dict[str, Any]:
    """Divergence criterion of the pilot contract, computed from the histories alone (so resume needs no extra state).

    ``baseline`` is the mean training loss of the first ``baseline_steps`` optimiser steps that had supervised elements.
    A window is the run of optimiser steps between two consecutive DEV evaluations; its value is the mean training loss
    of its steps with supervised elements. The run has diverged when the last ``evaluations`` windows ALL exceed
    ``factor * baseline``. A window without usable steps is ignored; one window at or below the threshold resets the
    streak, so a short oscillation is not divergence. A non-positive baseline disables the check and says so.
    """
    usable = [(row["step"], row["loss"]) for row in train_history if row.get("skipped") is None]
    check: dict[str, Any] = {"state": "baseline_not_ready", "baseline": None, "factor": factor, "evaluations": evaluations,
                             "streak": 0, "windows": []}
    if len(usable) < baseline_steps:
        return check
    baseline = sum(loss for _, loss in usable[:baseline_steps]) / baseline_steps
    check["baseline"] = baseline
    if not math.isfinite(baseline) or baseline <= 0.0:
        check["state"] = "disabled_baseline_not_positive"
        return check
    windows, previous = [], 0
    for boundary in sorted({step for step in evaluation_steps if step > 0}):
        losses = [loss for step, loss in usable if previous < step <= boundary]
        if losses:
            mean = sum(losses) / len(losses)
            windows.append({"end_step": boundary, "steps": len(losses), "mean_loss": mean, "ratio": mean / baseline})
        previous = boundary
    streak = 0
    for window in reversed(windows):
        if window["ratio"] <= factor:
            break
        streak += 1
    check.update(state="diverged" if streak >= evaluations else "ok", streak=streak, windows=windows[-evaluations:])
    return check


def _check_real_data_stops(config: "TrainConfig") -> None:
    if config.max_seconds is None or config.divergence_factor is None:
        raise StopConditionsError("Real data needs explicit max_seconds and divergence_factor (stop conditions of the pilot contract)")
    if (config.max_seconds > PILOT_MAX_SECONDS or config.divergence_factor > PILOT_DIVERGENCE_FACTOR
            or config.divergence_evaluations > PILOT_DIVERGENCE_EVALUATIONS):
        raise StopConditionsError(
            f"Stop conditions looser than the pilot contract: max_seconds <= {PILOT_MAX_SECONDS:g}, "
            f"divergence_factor <= {PILOT_DIVERGENCE_FACTOR:g}, divergence_evaluations <= {PILOT_DIVERGENCE_EVALUATIONS}")
    if config.divergence_baseline_steps != PILOT_DIVERGENCE_BASELINE_STEPS or config.eval_every > PILOT_EVAL_EVERY_MAX:
        raise StopConditionsError(
            f"The divergence criterion is defined by divergence_baseline_steps == {PILOT_DIVERGENCE_BASELINE_STEPS} and "
            f"eval_every <= {PILOT_EVAL_EVERY_MAX}; other values would weaken or switch it off")


def _check_real_data_scope(model: nn.Module, config: "TrainConfig") -> None:
    """Model kind and sample budget that real data may use in the pilot."""
    if type(model) is not DevGraphModel:
        raise PilotScopeError("Real data is trained with the FP32 DevGraphModel only; a QAT model is not authorised (DEC-10)")
    limit = pilot_task_limits(config.task)["batch_size"]
    if config.batch_size > limit or config.accumulation_steps != 1:
        raise PilotScopeError(f"Real data: batch_size <= {limit} and accumulation_steps == 1 (pilot budget of {config.task})")


def _bind_to_approved_data(gate: dict[str, Any], train_source: TrainingSource, dev_source: TrainingSource) -> dict[str, Any]:
    """The owner may pin the approved data in the config; every pin that is set must match the dataset in use.

    ``approved_split_manifest_sha256`` is compared with the ``splits`` pin and ``approved_annotation_manifest_sha256`` with
    the ``records`` pin of the adapter config; ``approved_development_group_ids`` (one list for all tasks) must contain every
    group of the dev source and no group of the train source. A pin left unset (null) is not checked, and the returned report
    says so. The report counts distinct group ids.
    """
    report: dict[str, Any] = {"approved_split_manifest_sha256": None, "approved_annotation_manifest_sha256": None,
                              "approved_development_group_ids": None}
    for key, pin in (("approved_split_manifest_sha256", "splits"), ("approved_annotation_manifest_sha256", "records")):
        approved = gate.get(key)
        if approved is None:
            continue
        if not (isinstance(approved, str) and len(approved) == 64 and all(c in "0123456789abcdef" for c in approved)):
            raise TrainingNotAuthorized(f"{key} is not a lower-case sha256 hex string")
        for source in (train_source, dev_source):
            config = getattr(source.dataset, "config", None)
            if not isinstance(config, dict) or not isinstance(config.get(pin), dict) or config[pin].get("sha256") != approved:
                raise TrainingNotAuthorized(f"{key} differs from the {pin} pin of the dataset in use")
        report[key] = approved
    groups = gate.get("approved_development_group_ids")
    if groups is not None:
        if not (isinstance(groups, list) and groups and all(isinstance(g, str) for g in groups)):
            raise TrainingNotAuthorized("approved_development_group_ids must be a non-empty list of group ids")
        dev_groups = {row["group_id"] for row in dev_source.dataset.records}
        train_groups = {row["group_id"] for row in train_source.dataset.records}
        if not dev_groups <= set(groups) or train_groups & set(groups):
            raise TrainingNotAuthorized("Not every dev group is in approved_development_group_ids, or an approved group is in train")
        report["approved_development_group_ids"] = len(set(groups))
    report["bound_to_data"] = report["approved_split_manifest_sha256"] is not None and report["approved_annotation_manifest_sha256"] is not None
    return report


class _Warmup:
    """Linear warm-up factor; a callable object so that its state is a plain dict."""

    def __init__(self, warmup_steps: int) -> None:
        self.warmup_steps = warmup_steps

    def __call__(self, step: int) -> float:
        return min(1.0, (step + 1) / self.warmup_steps)


@dataclass
class TrainResult:
    status: str  # "completed", "stopped_non_finite", "stopped_time_cap" or "stopped_diverged"
    stop_detail: str | None
    global_step: int
    epoch: int
    train_history: list[dict[str, Any]]
    dev_history: list[dict[str, Any]]
    best: dict[str, Any] | None
    best_error: str | None
    checkpoints: list[dict[str, Any]]  # written by this invocation
    masked_bce_channels: list[str]
    bce_audit: dict[str, dict[str, int]]
    train_label_provenance: dict[str, Any]  # sampled train items: canonical class and declared detail
    steps_without_supervision: int
    unused_train_items: int  # coarse frames that fit no contiguous window and are never trained on
    device: str = "cpu"
    elapsed_seconds: float = 0.0  # wall clock of this fit() invocation
    stop_conditions: dict[str, Any] = field(default_factory=dict)  # configured limits and the last divergence check
    elapsed_seconds_total: float = 0.0  # this invocation plus the clock stored in the checkpoint it resumed from
    authorisation: dict[str, Any] = field(default_factory=dict)  # real data: gate config, code and owner approvals of this run

    def to_dict(self) -> dict[str, Any]:
        return asdict(self)


class Trainer:
    def __init__(self, model: nn.Module, train_source: TrainingSource, dev_source: TrainingSource,
                 config: TrainConfig, out_dir: Path | str) -> None:
        for source, split in ((train_source, "train"), (dev_source, "dev")):
            if source.split != split:
                raise SplitError(f"The loop takes a {split!r} source here; got {source.split!r} "
                                 "(test is never iterated)")
            if source.task != config.task or source.allow_machine_draft_for_loader_check:
                raise ValueError("Source task differs from the config, or the source is in loader-check mode")
        if getattr(model, "semantic_task_id", config.task) != config.task:
            raise ValueError("Model belongs to another task")
        self.authorisation: dict[str, Any] = {"real_data": False}
        if not (train_source.synthetic and dev_source.synthetic):
            gate = pilot_gate()
            if gate["training_authorized"] is not True:
                raise TrainingNotAuthorized("configs/model_training.json does not hold training_authorized: true "
                                            "(only the JSON literal true opens the gate)")
            check_real_pair(train_source, dev_source)
            cap = gate["max_steps"]
            if type(cap) is not int or cap < 1:
                raise TrainingNotAuthorized("The pilot step cap of configs/model_training.json is not a positive integer")
            if config.max_steps > cap:
                raise ValueError("max_steps exceeds the pilot cap for real data")
            _check_real_data_stops(config)
            _check_real_data_scope(model, config)
            self.authorisation = {"real_data": True, "gate_config_sha256": gate["config_sha256"], "code_sha256": _code_sha256(),
                                  **_bind_to_approved_data(gate, train_source, dev_source)}
        self.model, self.train_source, self.dev_source, self.config = model, train_source, dev_source, config
        self._admitted = (model, train_source, dev_source, config)    # what the gates above looked at, by identity
        self.out_dir = Path(out_dir)
        self.device = resolve_device(config.device)
        self.model.to(self.device)
        self.loss_fn = build_loss(config.task, bce_weight=config.bce_weight,
                                  regression_weight=config.regression_weight, class_weight=config.class_weight,
                                  ctc_weight=config.ctc_weight)
        self.optimizer = torch.optim.AdamW(model.parameters(), lr=config.learning_rate,
                                           weight_decay=config.weight_decay)
        self.scheduler = (torch.optim.lr_scheduler.LambdaLR(self.optimizer, _Warmup(config.warmup_steps))
                          if config.warmup_steps else None)
        self.sampler = build_sampler(train_source, batch_size=config.batch_size, seed=config.data_order_seed,
                                     sequence_frames=config.sequence_frames)
        self.config_sha256 = canonical_sha256({"config": config.identity(), "train": train_source.describe(),
                                               "dev": dev_source.describe()})
        self.global_step = self.epoch = self.step_in_epoch = self.steps_without_supervision = 0
        self.train_history: list[dict[str, Any]] = []
        self.dev_history: list[dict[str, Any]] = []
        self.checkpoints: list[dict[str, Any]] = []
        self.bce_audit: dict[str, dict[str, int]] = {}
        self.label_audit: dict[str, Any] = {}
        self.masked_channels: list[str] = []
        self.started: float | None = None
        self.elapsed_before = 0.0   # seconds spent by the invocations before a resume (from the checkpoint)
        self._elapsed_seen = 0.0    # cumulative seconds at the last cap check or checkpoint (cap set); stored in checkpoints
        self.divergence: dict[str, Any] | None = None

    def _audit_train_data(self) -> None:
        """Sample trainable items: label provenance, and BCE polarity counts for the dense tasks.

        One-sided BCE channels are refused (or masked on request) before any optimiser step.
        """
        candidates = self.sampler.indices
        generator = torch.Generator().manual_seed(stable_seed("audit", self.config.data_order_seed))
        picks = torch.randperm(len(candidates), generator=generator).tolist()[:self.config.audit_max_items]
        totals: dict[str, dict[str, int]] = {}
        canonical, detail = Counter(), Counter()
        for pick in picks:
            batch = self.train_source.batch([candidates[pick]], aug_seed=0)
            canonical.update(batch.label_sources)
            detail.update(batch.label_source_detail)
            if TASK_HEADS[self.config.task]:
                for key, counts in bce_channel_counts(batch.supervision).items():
                    total = totals.setdefault(key, {"positives": 0, "negatives": 0})
                    total["positives"] += counts["positives"]
                    total["negatives"] += counts["negatives"]
        self.label_audit = {"sampled_items": len(picks), "label_source": dict(sorted(canonical.items())),
                            "label_source_detail": dict(sorted(detail.items()))}
        self.bce_audit = totals
        one_sided = positive_only_channels(totals)
        if one_sided and self.config.positive_only_bce == "refuse":
            raise PositiveOnlyBceError("BCE channels with one-sided supervision are degenerate: "
                                       f"{ {k: totals[k] for k in one_sided} }")
        self.masked_channels = one_sided

    def _micro_batch(self, unit: tuple[int, ...], aug_seed: int) -> tuple[Tensor, dict[str, float], dict[str, int]]:
        batches = [b.to(self.device) for b in self.train_source.unit(unit, aug_seed=aug_seed)]
        outputs = run_window(self.model, self.config.task, batches, bptt=self.config.bptt_through_state)
        total, weighted, counts = 0.0, {}, {}
        for batch, frame_outputs in zip(batches, outputs):
            supervision = batch.supervision
            if self.masked_channels:
                supervision = mask_bce_channels(supervision, self.masked_channels)
            if self.config.task == "ocr_line32x160" and self.device.type != "cpu":
                # aten::_ctc_loss has no MPS kernel; the copy is tracked by autograd, so gradients still flow back.
                frame_outputs = {k: v.cpu() for k, v in frame_outputs.items()}
                supervision = supervision_to(supervision, "cpu")
            result = self.loss_fn(frame_outputs, supervision)
            total = total + result.total
            for name, value in result.components.items():
                n = result.supervised_elements[name]
                weighted[name] = weighted.get(name, 0.0) + float(value.detach()) * n
                counts[name] = counts.get(name, 0) + n
        return total / len(batches), weighted, counts

    def _optimiser_step(self, group: list[tuple[int, ...]], first_unit: int) -> dict[str, Any]:
        config, step = self.config, self.global_step + 1
        params = [p for p in self.model.parameters() if p.requires_grad]
        self.optimizer.zero_grad(set_to_none=True)
        weighted: dict[str, float] = {}
        counts: dict[str, int] = {}
        loss_sum = 0.0
        try:
            for position, unit in enumerate(group):
                aug_seed = stable_seed("aug", config.data_order_seed, self.epoch, first_unit + position)
                loss, unit_weighted, unit_counts = self._micro_batch(unit, aug_seed)
                if not torch.isfinite(loss):
                    raise _NonFinite(f"non-finite loss at optimiser step {step}")
                (loss / len(group)).backward()
                loss_sum += float(loss.detach()) / len(group)
                for name, n in unit_counts.items():
                    weighted[name] = weighted.get(name, 0.0) + unit_weighted[name]
                    counts[name] = counts.get(name, 0) + n
        except FloatingPointError as error:
            raise _NonFinite(f"non-finite loss at optimiser step {step}: {error}") from error
        record = {"step": step, "epoch": self.epoch, "loss": loss_sum, "lr": self.optimizer.param_groups[0]["lr"],
                  "supervised_elements": counts, "skipped": None, "grad_norm": None,
                  "components": {k: weighted[k] / counts[k] if counts[k] else 0.0 for k in counts}}
        if sum(counts.values()) == 0:
            self.optimizer.zero_grad(set_to_none=True)
            self.steps_without_supervision += 1
            record["skipped"] = "no_supervised_elements"
            return record
        norm = torch.nn.utils.clip_grad_norm_(params, config.grad_clip_norm)
        if not torch.isfinite(norm):
            raise _NonFinite(f"non-finite gradient norm at optimiser step {step}")
        self.optimizer.step()
        if self.scheduler is not None:
            self.scheduler.step()
        if not all(bool(torch.isfinite(p).all()) for p in self.model.parameters()):
            raise _NonFinite(f"non-finite parameters after optimiser step {step}")
        record["grad_norm"] = float(norm)
        return record

    def _append_log(self, name: str, row: dict[str, Any]) -> None:
        with open(self.out_dir / name, "a") as handle:
            handle.write(json.dumps(row, sort_keys=True, allow_nan=False) + "\n")

    def _clock(self) -> float:
        """Cumulative seconds: the clock stored by the invocations before a resume plus this invocation so far."""
        return self.elapsed_before + (0.0 if self.started is None else _now() - self.started)

    def _evaluate_and_checkpoint(self) -> None:
        config = self.config
        report = evaluate(self.model, self.dev_source, "dev", batch_size=config.eval_batch_size,
                          sequence_frames=config.sequence_frames, objectness_threshold=config.objectness_threshold)
        name = f"step_{self.global_step:08d}.pt"
        entry = {"step": self.global_step, "checkpoint": f"checkpoints/{name}", "report": report}
        self.dev_history.append(entry)
        if config.max_seconds is not None:
            self._elapsed_seen = self._clock()   # after the DEV pass, right before the file is written (N-01)
        info = save_checkpoint(
            self.out_dir / "checkpoints" / name, model=self.model, optimizer=self.optimizer,
            scheduler=self.scheduler, global_step=self.global_step, epoch=self.epoch,
            step_in_epoch=self.step_in_epoch, config=asdict(config), config_sha256=self.config_sha256,
            data_manifest_sha256=self.train_source.manifest_sha256,
            history={"train": self.train_history, "dev": self.dev_history,
                     "masked_bce_channels": self.masked_channels, "train_label_provenance": self.label_audit,
                     "elapsed_seconds": self._elapsed_seen})
        self.checkpoints.append({"step": self.global_step, "path": f"checkpoints/{name}", "sha256": info["sha256"]})
        self._append_log("dev_history.jsonl", {**entry, "sha256": info["sha256"]})

    def _read_resume(self, path: Path | str) -> dict[str, Any]:
        """Load a checkpoint and check what needs no data audit: the identity of config and data, the graph and the scheduler, and the stored clock."""
        payload = load_checkpoint(path)
        if payload["config_sha256"] != self.config_sha256:
            raise CheckpointIntegrityError("Checkpoint config hash differs from this run (config or data changed)")
        if payload["data_manifest_sha256"] != self.train_source.manifest_sha256:
            raise CheckpointIntegrityError("Checkpoint data manifest differs from the train source")
        check_resume_compatibility(payload, self.model, self.scheduler)    # before the clock may stop the run at once (Q-01)
        if "elapsed_seconds" in payload["history"]:
            elapsed = payload["history"]["elapsed_seconds"]
        elif self.authorisation["real_data"]:
            raise CheckpointIntegrityError("Checkpoint has no elapsed_seconds: on real data the cumulative wall-clock cap "
                                           "could not be proved")
        else:
            elapsed = 0.0   # absent in checkpoints written without a cap (synthetic runs only)
        if isinstance(elapsed, bool) or not isinstance(elapsed, (int, float)) or not math.isfinite(elapsed) or elapsed < 0:
            raise CheckpointIntegrityError("Checkpoint elapsed_seconds is not a finite non-negative number")
        self.elapsed_before = self._elapsed_seen = float(elapsed)
        return payload

    def _cap_reached_at_resume(self, payload: dict[str, Any]) -> bool:
        """The stored clock already reaches the cap while work remains (a finished run is never turned into a stopped one)."""
        cap = self.config.max_seconds
        return cap is not None and payload["global_step"] < self.config.max_steps and self.elapsed_before >= cap

    def _stop_at_resume(self, payload: dict[str, Any]) -> TrainResult:
        """Report the checkpoint's state as stopped_time_cap without reading data or taking a step."""
        history = payload["history"]
        self.global_step, self.epoch, self.step_in_epoch = payload["global_step"], payload["epoch"], payload["step_in_epoch"]
        self.train_history, self.dev_history = history["train"], history["dev"]
        self.masked_channels, self.label_audit = history["masked_bce_channels"], history.get("train_label_provenance", {})
        return self._finish("stopped_time_cap", f"wall-clock cap of {self.config.max_seconds:g} s already reached by the "
                                                f"checkpoint ({self.elapsed_before:.6g} s stored); resume stopped before reading "
                                                "data or taking a step")

    def _restore(self, payload: dict[str, Any]) -> None:
        if payload["history"]["masked_bce_channels"] != self.masked_channels:
            raise CheckpointIntegrityError("Masked BCE channels differ from the checkpointed run")
        restore_training_state(payload, self.model, self.optimizer, self.scheduler)
        restore_rng(payload["rng"])
        self.global_step, self.epoch = payload["global_step"], payload["epoch"]
        self.step_in_epoch = payload["step_in_epoch"]
        self.train_history, self.dev_history = payload["history"]["train"], payload["history"]["dev"]

    def _resume(self, path: Path | str) -> None:
        self._restore(self._read_resume(path))

    def _diverged(self) -> str | None:
        """Run the divergence criterion after a DEV evaluation; return the stop detail or None."""
        config = self.config
        if config.divergence_factor is None:
            return None
        self.divergence = divergence_check(self.train_history, [entry["step"] for entry in self.dev_history],
                                           factor=config.divergence_factor, baseline_steps=config.divergence_baseline_steps,
                                           evaluations=config.divergence_evaluations)
        if self.divergence["state"] != "diverged":
            return None
        last = self.divergence["windows"][-1]
        return (f"training loss diverged: the last {config.divergence_evaluations} DEV-evaluation windows all exceed "
                f"{config.divergence_factor:g}x the baseline {self.divergence['baseline']:.6g} "
                f"(latest window mean {last['mean_loss']:.6g} ending at step {last['end_step']})")

    def _finish(self, status: str, detail: str | None) -> TrainResult:
        metric, mode = self.config.selection()
        best, best_error = None, None
        try:
            best = select_best_checkpoint(self.dev_history, metric, mode,
                                          expected_data_manifest_sha256=self.dev_source.manifest_sha256)
        except SelectionError as error:
            best_error = str(error)
        elapsed = 0.0 if self.started is None else _now() - self.started
        return TrainResult(status, detail, self.global_step, self.epoch, self.train_history, self.dev_history,
                           best, best_error, self.checkpoints, self.masked_channels, self.bce_audit,
                           self.label_audit, self.steps_without_supervision, len(self.train_source) - len(self.sampler.indices),
                           str(self.device), elapsed_seconds=elapsed, elapsed_seconds_total=self.elapsed_before + elapsed,
                           authorisation=self.authorisation,
                           stop_conditions={"max_seconds": self.config.max_seconds, "divergence_factor": self.config.divergence_factor,
                                            "divergence_baseline_steps": self.config.divergence_baseline_steps,
                                            "divergence_evaluations": self.config.divergence_evaluations,
                                            "divergence_last_check": self.divergence})

    def fit(self, resume_from: Path | str | None = None) -> TrainResult:
        if any(now is not then for now, then in zip((self.model, self.train_source, self.dev_source, self.config), self._admitted)):
            raise AdmissionChanged("The model, a source or the config was replaced after the Trainer was admitted; build a new Trainer")
        config = self.config
        self.started = _now()
        self.out_dir.mkdir(parents=True, exist_ok=resume_from is not None)
        (self.out_dir / "checkpoints").mkdir(exist_ok=True)
        torch.manual_seed(config.seed)
        random.seed(config.seed)
        np.random.seed(config.seed % (2 ** 32))
        payload = None if resume_from is None else self._read_resume(resume_from)
        if payload is not None and self._cap_reached_at_resume(payload):
            return self._stop_at_resume(payload)
        self._audit_train_data()
        self.model.train()
        if payload is not None:
            self._restore(payload)
        elif config.eval_at_start:
            self._evaluate_and_checkpoint()
        while self.global_step < config.max_steps:
            units = self.sampler.epoch(self.epoch)
            per_epoch = len(units) // config.accumulation_steps
            if per_epoch == 0:
                raise ValueError("An epoch holds fewer units than one accumulation group")
            epoch = self.epoch
            while self.epoch == epoch and self.global_step < config.max_steps:
                first = self.step_in_epoch * config.accumulation_steps
                try:
                    record = self._optimiser_step(units[first:first + config.accumulation_steps], first)
                except _NonFinite as stop:
                    return self._finish("stopped_non_finite", str(stop))
                self.global_step += 1
                self.step_in_epoch += 1
                if self.step_in_epoch == per_epoch:
                    self.epoch, self.step_in_epoch = self.epoch + 1, 0
                self.train_history.append(record)
                self._append_log("train_log.jsonl", record)
                evaluated = False
                if self.global_step % config.eval_every == 0 or self.global_step == config.max_steps:
                    self._evaluate_and_checkpoint()
                    evaluated = True
                    detail = self._diverged()
                    if detail is not None:
                        return self._finish("stopped_diverged", detail)
                if config.max_seconds is not None and self.global_step < config.max_steps:
                    if not evaluated:   # after an evaluation the clock was read right before its checkpoint was written
                        self._elapsed_seen = self._clock()
                    if self._elapsed_seen >= config.max_seconds:
                        if not evaluated:
                            self._evaluate_and_checkpoint()
                        return self._finish("stopped_time_cap", f"wall-clock cap of {config.max_seconds:g} s reached "
                                                                f"after optimiser step {self.global_step}")
        return self._finish("completed", None)


def train(model: nn.Module, train_source: TrainingSource, dev_source: TrainingSource, config: TrainConfig,
          out_dir: Path | str, *, resume_from: Path | str | None = None) -> TrainResult:
    """Train ``model`` for ``config.max_steps`` optimiser steps; resume from a checkpoint if given."""
    return Trainer(model, train_source, dev_source, config, out_dir).fit(resume_from)
