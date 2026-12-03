r"""Direction C trainer for the coarse graphs on still images: many cold-start frames per optimiser step (07/11/2026).

Why: on 07/11/2026 the frozen ``software.training.loop.Trainer`` trained the A95 coarse graph at about 6 frames/s
(batch 1 forced by the stateful graph, a DEV pass every 16 steps, per-step logging), while the same forward + backward
on the MPS GPU measured 45 frames/s at batch 1 and 339 frames/s at batch 16 (coarse_b_20261107/PLAN_HUONG_B_20261107.md).
Every public coarse chain so far stayed under-fitted (train and dev metrics alike; the 512-image probes fitted to
AP50 0.33 only after ~40 epochs), and Direction B alone (log sizes + CIoU, ``coarse_box_b``) moved dev AP50 by +0.004
in its first stage. Direction C of DE_XUAT_KIEN_TRUC_COARSE_20261102.md is exactly this: a still image has no temporal
context, so its P4 branch starts cold (``old = 0``) and frames can be batched without changing the model's forward.

``cold_forward`` runs the graph's node modules in graph order on a (B, C, H, W) batch with the LIF fed ``old = 0`` for
every frame: per frame it equals ``GraphModel.forward`` of a cold-start frame (checked in tests); the deployed graph,
its operators and the batch-1 inference are unchanged. Nothing in ``software/training`` or ``software/ml`` changes.

The batched OBJECTIVE is not the frozen Trainer's (audit fix 07/11/2026, finding F11): the frozen Trainer calls the loss
once per frame and averages the frame losses; here every term of ``DenseDirectionBLoss`` (or of the partial loss) is the
mean over the supervised elements of the WHOLE batch, so a crowded frame weighs in proportion to its supervised cells and
a frame without boxes no longer dilutes the box terms. The summary records ``loss_reduction``. Batch size, learning-rate
schedule, GPU photometric noise and this normalisation changed together with Direction C: a comparison with the batch-1
chains is not a one-factor ablation.

``--draw-keys per_process`` (08/11/2026) restores the as-run per-worker keys of stages 3-6 below; it exists only for the
control arm of stage 7 (fixed versus as-run draws, PLAN_HUONG_B_20261107.md) and is recorded as ``data_parameters.draw_keys``.

Negative-cell draws (audit fix 07/11/2026, finding F5) are keyed by (sample id, ``draw_salt``, copy, epoch): before every
read ``StillFrames`` pins the dataset's draw count to the epoch of the visit (``pin_draw_count``), so the draw does not
depend on how many DataLoader workers hold their own copy of the dataset. Until 07/11/2026 the key was a per-process
access counter: a frame met by a worker for the first time got the draw of count 0 again, whatever the epoch (re-counted
from the recorded parameters of the as-run stages with 5 to 7 workers: 3.2 to 3.9 distinct draws per frame over 8 to 13
epochs in stages 4-6, 60 to 70 % of the visits replaying an earlier draw of the same stage).

Guards kept from the frozen Trainer (real data only, which is all this trainer accepts): the gate of
``configs/model_training.json`` must hold ``training_authorized: true`` with the approved split/records pins bound to
the data in use (the caller's gate script opens it for the run and restores it); train and dev come from one adapter
with no shared sample or group (``check_real_pair``); ``max_seconds`` <= 1800 per run (``PILOT_MAX_SECONDS``);
``max_steps`` within the gate's step cap; a non-finite loss or clipped gradient norm stops the run before the update, a
non-finite parameter after an update stops it too (checked at every log interval, before every checkpoint and before the
final save; ``stopped_non_finite_parameters``, and non-finite weights are never written as a checkpoint or as the last
state); a divergence check (mean loss of a window of 50 steps above ``PILOT_DIVERGENCE_FACTOR`` x the mean of the first 10
steps for 3 windows in a row); a row the encoder refuses raises, as in the frozen path (``--skip-unencodable`` opts into
skipping and counts the rows); test roles are never read; checkpoints and the summary go to a new directory. A run that
reaches ``max_steps`` is ``completed`` even when the cap is reached at the same moment.

Not kept (listed in ``GUARDS_NOT_KEPT`` and in every summary as ``guards_not_kept``): the pilot batch budget of the coarse
task (1) -- the reason for this trainer; the session decided it under the owner's delegation of 28/10/2026 for every
permission-type decision on the training path --, the train-data audit of ``Trainer._audit_train_data`` (a one-sided BCE
channel is not refused and no label-provenance audit is recorded), the ``DevGraphModel`` scope check, the per-sample
role/task/machine_draft checks of ``TrainingSource._load``, DEV evaluation every 16 steps and divergence windows of at most
16 steps (here: an AP50 monitor at the checkpoints and windows of 50 steps), the skip of a step without supervised
elements, and resume.

The in-run monitor (``dev_ap50``, vehicle AP50) reads ``--dev-monitor`` (alias ``--monitor-rows``) dev rows chosen by
``--monitor-select``: ``stratified`` (default) takes an equal share of every source dataset that has rows with exhaustive
vehicle coverage, each dataset's rows in the hash order of ``PublicDataset`` subsets; ``first`` takes the first rows in
record order, which is what the stage 3-6 runs used (96 rows with 411 vehicle GT in every checkpoint of every summary; all
COCO according to the audit's replay of the records). The summary records the rule and the row counts per dataset. A
monitor of 96 images is a progress indicator, not an instrument for a 0.003 margin.

    .venv/bin/python -B -m software.public_data.train_coarse_batched --graph perception_coarse_dev_a95 \
        --data rc3 --data public:<built> --no-rc3-rows --cache-dir <cache> --init <state> --batch-size 16 --out <new dir>
"""
from __future__ import annotations

import argparse
from collections import Counter
import hashlib
import json
import math
from pathlib import Path
import sys
import time
from typing import Any, Mapping, NamedTuple, Sequence

import numpy as np
import torch
from torch import Tensor, nn

from software.ml.losses import DenseTarget, Supervision
from software.training.augment import build_policy

from .coarse_box_b import BOX_ENCODINGS, COARSE_LOSSES, DenseDirectionBLoss, reset_size_channels
from .coarse_graph_v2 import INIT_SEED
from .coarse_graphs import COARSE_GRAPH_IDS, RESIDUAL_GRAPH_IDS, TASK, build_graph_model
from .encoders import EncodeError
from .train_public import init_encoding_refusal, load_data, load_state, parse_max_box, resolve_graph

DECISION = ("Direction C (batch > 1 for still images, every frame a cold start) decided by the session on 07/11/2026 "
            "under the owner's 28/10/2026 delegation of training-path permissions, after measuring 6 frames/s with "
            "the frozen Trainer against 339 frames/s at batch 16 on the same GPU; owner request of 07/11/2026: "
            "upgrade the A90/A95 coarse detector (Direction B) towards AP50 >= 0.40 (minimum 0.30)")

_now = time.monotonic                 # module-level so that tests can replace the clock (as software.training.loop._now)
GRAD_CLIP_NORM = 1.0
LOG_EVERY = 50                        # optimiser steps per log row = one divergence window
DIVERGENCE_BASELINE_STEPS = 10        # the baseline of the divergence check: mean loss of the first steps
MAX_EMPTY_BATCHES = 100               # --skip-unencodable: this many batches in a row without an encodable row end the run
MAX_REPORTED_TENSORS = 20             # names listed in a non-finite-parameter record
MONITOR_SELECTS = ("stratified", "first")
DRAW_KEYS = ("epoch", "per_process")       # per_process: the as-run draws of stages 3-6, for a control arm only
DRAW_KEY_RECORDS = {
    "epoch": "neg|<sample id>|<draw_salt>|[copy<k>|]<epoch>: the draw count is pinned to the epoch before every read, "
             "independent of --workers",
    "per_process": "neg|<sample id>|<draw_salt>|[copy<k>|]<count>: count = earlier reads of the row by the SAME process "
                   "(the as-run behaviour of stages 3-6: with DataLoader workers a frame replays earlier draws; control arm "
                   "of stage 7 only)",
}
RUN_RECORD = "direction_b_options.json"     # same name as train_public's record, listed in coarse_box_b.ENCODING_RECORDS
RUN_RECORD_SCHEMA = "EITS_PUBLIC_DIRECTION_C_RUN_1"
LOSS_REDUCTION = "pooled_over_batch"
LOSS_REDUCTION_NOTE = ("every term is the mean over the supervised elements of the whole batch (masked per-element values "
                       "summed over all frames / the number of supervised elements of all frames), not the mean of the "
                       "per-frame losses of the frozen Trainer")
GUARDS_NOT_KEPT = (
    "pilot batch budget of the coarse task (batch 1, windows of 2 frames): this is Direction C, batch_size frames per "
    "optimiser step, decided by the session under the owner's delegation of 28/10/2026",
    "Trainer._audit_train_data: a BCE channel supervised with one polarity is neither refused nor masked and no "
    "label-provenance audit is recorded (a one-sided objectness channel trains a constant-logit objective for the whole window)",
    "type(model) is DevGraphModel scope check (the model is built here by build_graph_model, which returns a DevGraphModel)",
    "per-sample role / task / machine_draft checks of TrainingSource._load (the loop reads dataset[index] directly; "
    "TrainingSource is built only for check_real_pair and the gate binding, and checks roles and task at construction)",
    "DEV evaluation at least every 16 steps and divergence windows of at most 16 steps: this trainer measures an AP50 "
    "monitor at its checkpoints and checks divergence over windows of 50 steps",
    "a step without supervised elements is not skipped (the frozen loop makes no optimiser step and reports it)",
    "resume, the AdmissionChanged identity check, DEV checkpoint selection and the cumulative wall-clock cap across "
    "resumes: there is no resume, every run starts in a new directory",
)
STATUS_PRECEDENCE = (
    "completed: step >= --max-steps, tested before the time cap (a run that finishes at the cap is not a stopped run)",
    "stopped_time_cap: elapsed >= --max-seconds, tested when the next batch arrives",
    "stopped_no_encodable_rows: --skip-unencodable and MAX_EMPTY_BATCHES batches in a row without one encodable row",
    "stopped_non_finite: the loss, then the clipped gradient norm, is not finite (before the update; nothing was applied)",
    "stopped_non_finite_parameters: a parameter or buffer is not finite after an update (checked at every log interval, "
    "before every checkpoint and before the final save); no last state is written",
    "stopped_diverged: at a log interval, the window mean loss exceeded the divergence factor x the baseline for the "
    "required number of windows in a row",
    "the first condition met ends the run; the check before the final save overrides any status with "
    "stopped_non_finite_parameters",
)
LOG_ROWS = {
    "train_log.jsonl": "one JSON row per LOG_EVERY optimiser steps, row_version 2: loss, grad_norm and components are means "
                       "over the window of those steps, grad_norm_max is its largest gradient norm (before clipping), lr is "
                       "the value of the LAST step of the window, last_step repeats loss, grad_norm and components of the "
                       "last step. Version 1 (the stage 3-6 logs of 07/11/2026) logged the window mean loss next to the "
                       "grad_norm, lr and components of the last step",
    "stdout": "one JSON line per checkpoint (tag, step, images_seen, seconds, sha256, dev_monitor) and a final status line",
}


def run_record(args: Any, graph_id: str) -> dict[str, Any]:
    """Options of a run that decide how its saved states are decoded and what they learned, written to ``RUN_RECORD`` when
    the run directory is created (before the first step)."""
    return {"schema": RUN_RECORD_SCHEMA, "writer": "train_coarse_batched", "graph_id": graph_id,
            "box_encoding": args.coarse_box_encoding, "coarse_loss": args.coarse_loss, "iou_weight": args.iou_weight,
            "box_l1_weight": args.box_l1_weight, "bce_weight": args.bce_weight, "regression_weight": args.regression_weight,
            "reset_box_channels": bool(args.reset_box_channels),
            "init": None if args.init is None else str(args.init)}


def cold_forward(model: nn.Module, x: Tensor) -> dict[str, Tensor]:
    """Raw heads of a batch of independent cold-start frames (the frozen forward, frame by frame, with ``old = 0``)."""
    graph = model.graph
    if x.ndim != 4 or tuple(x.shape[1:]) != tuple(graph["input"]["shape_chw"]) or x.dtype != torch.float32:
        raise ValueError("cold_forward expects FP32 NCHW of the graph input")
    values = {graph["input"]["id"]: x}
    for node in graph["layers"]:
        args = [values[source] for source in node["inputs"]]
        module = model.nodes[node["name"]]
        if node["op"] == "recurrent_lif":
            spikes, _membrane, _integrated = module(args[0], args[0].new_zeros(args[0].shape))
            out = spikes
        else:
            out = module(*args)
        if tuple(out.shape[1:]) != tuple(node["output_shape_chw"]):
            raise RuntimeError(f"output geometry failed at {node['name']}")
        values[node["output"]] = out
    return {output["id"]: values[output["id"]] for output in graph["outputs"]}


class Dropped(NamedTuple):
    """A row the encoder refused under ``--skip-unencodable``: its position in the train set and the epoch of the visit."""

    index: int
    epoch: int


class Collated(NamedTuple):
    """One collated batch: ``count`` rows reached the tensors, ``dropped`` rows were skipped (``images`` is None when
    ``count`` is 0)."""

    images: Any
    valid: Any
    supervision: Any
    count: int
    dropped: tuple


class StillFrames(torch.utils.data.Dataset):
    """Train frames; index k = epoch * N + i. With ``cpu_augment`` the task's photometric policy is applied here (draws
    keyed by seed, epoch, i); otherwise the frame is returned as loaded and ``gpu_photometric`` applies the same chain to
    the whole batch on the device (cheaper on a loaded CPU).

    Before a row is read, the draw count of a dataset that has draws is pinned to the epoch (audit fix 07/11/2026, F5):
    the negative subset of (frame, epoch) is then the same in every worker process and for every ``--workers``.
    ``pin_draws=False`` keeps the as-run behaviour of stages 3-6 (a per-process access counter: with DataLoader workers a
    frame replays earlier draws); it exists for the stage-7 control arm (``--draw-keys per_process``), never as a default.
    A row the encoder refuses raises (as in the frozen path) unless ``skip_unencodable``, which returns a ``Dropped`` marker
    that ``collate`` counts."""

    def __init__(self, data: Any, seed: int, augment: bool = True, cpu_augment: bool = False,
                 skip_unencodable: bool = False, pin_draws: bool = True) -> None:
        self.data, self.seed, self.skip_unencodable, self.pin_draws = data, seed, skip_unencodable, pin_draws
        self.policy = build_policy(TASK) if augment and cpu_augment else None

    def __len__(self) -> int:
        return len(self.data)

    def __getitem__(self, k: int):
        n = len(self.data)
        epoch, index = divmod(int(k), n)
        pin = getattr(self.data, "pin_draw_count", None) if self.pin_draws else None
        if pin is not None:
            pin(index, epoch)
        try:
            item = self.data[index]
        except EncodeError:
            if not self.skip_unencodable:
                raise
            return Dropped(index, epoch)
        image, valid = item.sample.image_chw, item.valid_pixels
        if self.policy is not None:
            key = hashlib.sha256(f"coarse_c|{self.seed}|{epoch}|{index}".encode()).digest()
            generator = torch.Generator().manual_seed(int.from_bytes(key[:8], "little"))
            image, _ = self.policy.apply(image, valid, self.policy.draw(generator, split="train"), generator)
        dense = {head: (target.values[0], target.valid[0]) for head, target in item.sample.supervision.dense.items()}
        return image, valid, dense


def collate(rows: list) -> Collated:
    """Stack the rows of a batch. ``Dropped`` markers (and None, the earlier marker) are counted, not stacked."""
    dropped = tuple(row if isinstance(row, Dropped) else Dropped(-1, -1) for row in rows if row is None or isinstance(row, Dropped))
    rows = [row for row in rows if row is not None and not isinstance(row, Dropped)]
    if not rows:
        return Collated(None, None, None, 0, dropped)
    images = torch.stack([row[0] for row in rows])
    valid = torch.stack([row[1] for row in rows])
    heads = rows[0][2].keys()
    dense = {head: DenseTarget(torch.stack([row[2][head][0] for row in rows]), torch.stack([row[2][head][1] for row in rows]))
             for head in heads}
    return Collated(images, valid, Supervision(dense=dense), len(rows), dropped)


def gpu_photometric(images: Tensor, valid: Tensor, generator: torch.Generator, policy: Any) -> Tensor:
    """The photometric chain of ``software.training.augment`` (gamma, contrast, brightness, sensor noise, round, clamp;
    padded pixels copied bit-exactly) applied per frame to a batch on its device. Five uniforms per frame are drawn on
    the CPU from ``generator`` with the policy's formulas; the noise is drawn on the device."""
    count = images.shape[0]
    u = torch.rand((count, 5), generator=generator, dtype=torch.float64)
    brightness = (2.0 * u[:, 0] - 1.0) * policy.brightness_levels
    contrast = policy.contrast[0] + u[:, 1] * (policy.contrast[1] - policy.contrast[0])
    gamma = torch.exp(math.log(policy.gamma[0]) + u[:, 2] * (math.log(policy.gamma[1]) - math.log(policy.gamma[0])))
    sigma = u[:, 3] * policy.noise_sigma_levels
    shape = (count, 1, 1, 1)
    as_device = lambda value: value.to(torch.float32).view(shape).to(images.device)
    x = images * 128.0 + 128.0
    x = 255.0 * (x / 255.0).clamp(0.0, 1.0).pow(as_device(gamma))
    x = (x - 128.0) * as_device(contrast) + 128.0 + as_device(brightness)
    x = x + torch.randn_like(x) * as_device(sigma)
    out = (torch.round(x).clamp(0.0, 255.0) - 128.0) / 128.0
    return torch.where(valid[:, None], out, images)


class EpochSampler(torch.utils.data.Sampler):
    """Endless seeded permutations: epoch e yields e * N + perm_e(i)."""

    def __init__(self, n: int, seed: int, start_epoch: int = 0) -> None:
        self.n, self.seed, self.start_epoch = n, seed, start_epoch

    def __iter__(self):
        epoch = self.start_epoch
        while True:
            generator = torch.Generator().manual_seed(int.from_bytes(
                hashlib.sha256(f"order|{self.seed}|{epoch}".encode()).digest()[:8], "little"))
            for i in torch.randperm(self.n, generator=generator).tolist():
                yield epoch * self.n + i
            epoch += 1


def _supervision_to(supervision: Supervision, device: torch.device) -> Supervision:
    return Supervision(dense={k: DenseTarget(t.values.to(device), t.valid.to(device)) for k, t in supervision.dense.items()})


def parameters_finite(model: nn.Module) -> bool:
    """True when every floating-point tensor of the state (parameters and buffers, what a checkpoint holds) is finite.
    One reduction per tensor and one host read: cheap enough for a log interval (audit fix 07/11/2026, F6/F52)."""
    flags = [torch.isfinite(tensor).all() for tensor in model.state_dict().values() if tensor.is_floating_point()]
    return bool(torch.stack(flags).all()) if flags else True


def non_finite_names(model: nn.Module) -> list[str]:
    """Names of the state tensors with a non-finite element (the slow path, after ``parameters_finite`` said no)."""
    return [name for name, tensor in model.state_dict().items()
            if tensor.is_floating_point() and not bool(torch.isfinite(tensor).all())]


def training_code_sha256() -> dict[str, str]:
    """SHA-256 of every module of ``software/training`` as it is on disk now: the code that applied the frozen guards."""
    import software.training as package
    directory = Path(package.__file__).resolve().parent
    return {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in sorted(directory.glob("*.py"))}


def option_errors(args: argparse.Namespace) -> list[str]:
    """Refusals of option values that would train on garbage or hide the cause of a failure (audit fix 07/11/2026, F6)."""
    errors = []
    finite = math.isfinite
    if not (finite(args.lr) and args.lr > 0):
        errors.append("--lr must be finite and positive")
    if not (finite(args.weight_decay) and args.weight_decay >= 0):
        errors.append("--weight-decay must be finite and non-negative")
    if not (finite(args.lr_min_factor) and 0 < args.lr_min_factor <= 1):
        errors.append("--lr-min-factor must be within (0, 1]")
    if args.warmup < 0:
        errors.append("--warmup must be >= 0")
    if args.batch_size < 1:
        errors.append("--batch-size must be >= 1")
    if args.workers < 0:
        errors.append("--workers must be >= 0")
    if not (finite(args.checkpoint_seconds) and args.checkpoint_seconds > 0):
        errors.append("--checkpoint-seconds must be finite and positive")
    if args.dev_monitor < 0:
        errors.append("--dev-monitor must be >= 0")
    if args.data_order_seed < 0:
        errors.append("--data-order-seed must be >= 0")
    if args.negative_ratio is not None and not (finite(args.negative_ratio) and args.negative_ratio > 0):
        errors.append("--negative-ratio must be positive")
    for name in ("iou_weight", "box_l1_weight", "bce_weight", "regression_weight"):
        if not (finite(getattr(args, name)) and getattr(args, name) >= 0):
            errors.append(f"--{name.replace('_', '-')} must be finite and non-negative")
    return errors


def _source_of(row: Any) -> str:
    return str(row.get("dataset") or "unknown") if isinstance(row, Mapping) else "unknown"


def _vehicle_exhaustive(row: Any) -> bool:
    if not isinstance(row, Mapping):
        return False
    coverage = (row.get("annotation") or {}).get("coverage") or {}
    return coverage.get("vehicle") == "exhaustive"


def equal_shares(limit: int, sizes: Mapping[str, int]) -> dict[str, int]:
    """Split ``limit`` rows equally over the sources, never beyond what a source has: the shortfall of a small source goes
    to the others (water filling); the remainder of an uneven split goes to the sources in name order."""
    shares = {name: 0 for name in sizes}
    remaining = min(max(int(limit), 0), sum(sizes.values()))
    active = sorted(name for name, size in sizes.items() if size > 0)
    while remaining > 0 and active:
        base, extra = divmod(remaining, len(active))
        given = 0
        for position, name in enumerate(active):
            take = min(base + (1 if position < extra else 0), sizes[name] - shares[name])
            shares[name] += take
            given += take
        remaining -= given
        active = [name for name in active if shares[name] < sizes[name]]
    return shares


def monitor_rows(records: Sequence[Any], limit: int, select: str = "stratified") -> tuple[list[int], dict[str, Any]]:
    """Indices of the dev rows the in-run monitor reads, and the record of how they were chosen (audit fix 07/11/2026,
    F7/F55). ``first``: the first ``limit`` rows in record order, whatever their coverage (the monitor of the stage 3-6
    runs: 96 COCO rows). ``stratified``: an equal share of every source dataset that has rows with exhaustive vehicle
    coverage (only those rows can score), each dataset's rows in the hash order of ``PublicDataset`` subsets
    (sha256('subset|' + sample id)); total ``min(limit, evaluable rows)``. Counts per dataset only, no sample id."""
    if select not in MONITOR_SELECTS:
        raise ValueError(f"monitor selection must be one of {MONITOR_SELECTS}")
    limit = max(int(limit), 0)
    sources = [_source_of(row) for row in records]
    evaluable = [_vehicle_exhaustive(row) for row in records]
    if select == "first":
        chosen = list(range(min(limit, len(records))))
        rule = ("the first rows of the dev role in record (sample id) order, whatever their coverage "
                "(the monitor of the stage 3-6 runs of 07/11/2026)")
    else:
        by_source: dict[str, list[int]] = {}
        for index, (source, ok) in enumerate(zip(sources, evaluable)):
            if ok:
                by_source.setdefault(source, []).append(index)
        for rows in by_source.values():
            rows.sort(key=lambda i: hashlib.sha256(("subset|" + records[i]["sample_id"]).encode()).hexdigest())
        shares = equal_shares(limit, {source: len(rows) for source, rows in by_source.items()})
        chosen = sorted(i for source, rows in by_source.items() for i in rows[:shares[source]])
        rule = ("equal share per source dataset among the rows with exhaustive vehicle coverage, each dataset's rows in "
                "the hash order sha256('subset|' + sample id); total min(rows requested, evaluable rows)")
    selected = Counter(sources[i] for i in chosen)
    present, scoring = Counter(sources), Counter(s for s, ok in zip(sources, evaluable) if ok)
    return chosen, {"select": select, "rule": rule, "rows_requested": limit, "rows_selected": len(chosen),
                    "per_dataset": dict(sorted(selected.items())), "dev_rows_per_dataset": dict(sorted(present.items())),
                    "dev_exhaustive_vehicle_rows_per_dataset": dict(sorted(scoring.items())),
                    "datasets_without_exhaustive_vehicle_rows": sorted(set(present) - set(scoring))}


@torch.no_grad()
def dev_ap50(model: nn.Module, dev: Any, device: torch.device, box_encoding: str, rows: int | Sequence[int]) -> dict[str, Any]:
    """Quick in-run monitor: object AP50 of vehicles over the dev rows ``rows`` (decode of evaluate_public). An int is
    the first ``rows`` rows (the monitor of the stage 3-6 runs); a sequence is the indices ``monitor_rows`` chose. Rows
    the encoder refuses are skipped and counted (as ``evaluate_public`` does), rows without exhaustive vehicle coverage
    cannot score and are counted too; the result also carries the counts and AP50 per source dataset."""
    from .decode import decode_category, iou
    from .evaluate_public import _ap, _skip_name
    from .render import letterbox_geometry
    indices = list(range(min(rows, len(dev)))) if isinstance(rows, int) else [int(i) for i in rows]
    model.eval()
    scored, n_gt, evaluated, not_scoring, skipped = [], 0, 0, 0, []
    by_dataset: dict[str, dict[str, Any]] = {}
    for index in indices:
        row = dev.records[index] if hasattr(dev, "records") else None
        if not _vehicle_exhaustive(row):
            not_scoring += 1
            continue
        try:
            item = dev[index]
        except EncodeError as error:
            skipped.append([_skip_name(row), str(error)[:80]])
            continue
        evaluated += 1
        bucket = by_dataset.setdefault(_source_of(row), {"rows": 0, "n_gt": 0, "scored": []})
        bucket["rows"] += 1
        outputs = cold_forward(model, item.sample.image_chw[None].to(device))
        width, height = row["image"]["width"], row["image"]["height"]
        rw, rh, left, top = letterbox_geometry(width, height)
        sx, sy = rw / width, rh / height
        gts = [[left + e["bbox"][0] * sx, top + e["bbox"][1] * sy, left + e["bbox"][2] * sx, top + e["bbox"][3] * sy]
               for e in row["annotation"]["entities"] if e["category"] == "vehicle" and not e.get("ignore")]
        gts = [g for g in gts if g[2] - g[0] >= 2 and g[3] - g[1] >= 2]
        n_gt += len(gts)
        bucket["n_gt"] += len(gts)
        taken = set()
        for det in decode_category(outputs, "vehicle", threshold=0.05, box_encoding=box_encoding):
            best, best_iou = None, 0.5
            for k, g in enumerate(gts):
                overlap = iou(det["bbox"], g)
                if k not in taken and overlap >= best_iou:
                    best, best_iou = k, overlap
            if best is not None:
                taken.add(best)
            scored.append((det["score"], best is not None))
            bucket["scored"].append((det["score"], best is not None))
    model.train()
    return {"rows": len(indices), "rows_evaluated": evaluated, "rows_without_exhaustive_vehicle": not_scoring,
            "rows_skipped_unencodable": len(skipped), "skipped_examples": skipped[:5], "n_gt": n_gt,
            "vehicle_ap50": _ap(scored, n_gt),
            "by_dataset": {name: {"rows": b["rows"], "n_gt": b["n_gt"], "vehicle_ap50": _ap(b["scored"], b["n_gt"])}
                           for name, b in sorted(by_dataset.items())}}


def main() -> None:
    code = {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in sorted(Path(__file__).parent.glob("*.py"))}
    training_code = training_code_sha256()
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--graph", required=True, choices=COARSE_GRAPH_IDS)
    parser.add_argument("--data", action="append", required=True)
    parser.add_argument("--no-rc3-rows", action="store_true")
    parser.add_argument("--cache-dir", type=Path)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--init", type=Path)
    parser.add_argument("--reset-box-channels", action="store_true")
    parser.add_argument("--batch-size", type=int, default=16)
    parser.add_argument("--workers", type=int, default=6)
    parser.add_argument("--lr", type=float, default=3e-4)
    parser.add_argument("--lr-schedule", choices=("constant", "cosine_time"), default="constant",
                        help="cosine_time: cosine from --lr to --lr-min-factor x lr over --max-seconds of wall clock")
    parser.add_argument("--lr-min-factor", type=float, default=0.05)
    parser.add_argument("--weight-decay", type=float, default=1e-4)
    parser.add_argument("--warmup", type=int, default=100)
    parser.add_argument("--max-steps", type=int, default=200_000, help="within the gate cap (run_gate opens 200000)")
    parser.add_argument("--max-seconds", type=float, default=1800.0)
    parser.add_argument("--checkpoint-seconds", type=float, default=300.0)
    parser.add_argument("--dev-monitor", "--monitor-rows", dest="dev_monitor", type=int, default=96,
                        help="dev rows of the in-run AP50 monitor (total, whatever --monitor-select)")
    parser.add_argument("--monitor-select", choices=MONITOR_SELECTS, default="stratified",
                        help="stratified: equal share of every source dataset with exhaustive vehicle rows, hash order; "
                             "first: the first rows in record order (the monitor of the stage 3-6 runs, COCO only)")
    parser.add_argument("--draw-keys", choices=DRAW_KEYS, default="epoch",
                        help="epoch: negative draws keyed by the epoch (default); per_process: the as-run per-worker "
                             "counter of stages 3-6, for a control arm only")
    parser.add_argument("--skip-unencodable", action="store_true",
                        help="skip (and count) train rows the encoder refuses; without it such a row aborts the run, as "
                             "in the frozen path")
    parser.add_argument("--data-order-seed", type=int, default=1750)
    parser.add_argument("--device", default="mps")
    parser.add_argument("--negative-ratio", type=float)
    parser.add_argument("--coarse-positive-cells", choices=("centre", "central"), default="central")
    parser.add_argument("--coarse-central-radius", type=int, default=1)
    parser.add_argument("--coarse-max-box")
    parser.add_argument("--coarse-box-encoding", choices=BOX_ENCODINGS, default="log")
    parser.add_argument("--coarse-loss", choices=COARSE_LOSSES, default="ciou")
    parser.add_argument("--iou-weight", type=float, default=0.2)
    parser.add_argument("--box-l1-weight", type=float, default=0.1)
    parser.add_argument("--bce-weight", type=float, default=1.0)
    parser.add_argument("--regression-weight", type=float, default=0.1)
    parser.add_argument("--no-augment", action="store_true")
    parser.add_argument("--print-pins", action="store_true")
    args = parser.parse_args()
    for message in option_errors(args):
        parser.error(message)
    # before any data is read, so that the pre-gate ``--print-pins`` call of a gate script refuses what the run refuses
    if args.reset_box_channels and (args.init is None or args.coarse_box_encoding != "log"):
        parser.error("--reset-box-channels needs --init and --coarse-box-encoding log")
    if args.init is not None and Path(args.init).is_file():
        refusal = init_encoding_refusal(args.init, args.coarse_box_encoding, args.reset_box_channels)
        if refusal:
            parser.error(f"--init: {refusal}")
    from software.training.data import TrainingSource, check_real_pair
    from software.training.losses import build_loss
    from software.training.loop import (PILOT_DIVERGENCE_EVALUATIONS, PILOT_DIVERGENCE_FACTOR, PILOT_MAX_SECONDS,
                                        _bind_to_approved_data, pilot_gate)
    graph_id = resolve_graph(TASK, args.graph)
    try:
        max_box = parse_max_box(args.coarse_max_box)
        options = dict(cache_dir=args.cache_dir, rc3_rows=not args.no_rc3_rows, coarse_positive_cells=args.coarse_positive_cells,
                       coarse_central_radius=args.coarse_central_radius, coarse_max_box_px=max_box,
                       coarse_box_encoding=args.coarse_box_encoding)
        train = load_data(TASK, args.data, "internal_train", max_items=None, negative_ratio=args.negative_ratio,
                          draw_salt=f"batched{args.data_order_seed}", **options)
        dev = load_data(TASK, args.data, "internal_validation", max_items=None, **options)
    except ValueError as error:
        parser.error(str(error))
    pins = {"approved_split_manifest_sha256": train.config["splits"]["sha256"],
            "approved_annotation_manifest_sha256": train.config["records"]["sha256"],
            "train_items": len(train), "dev_items": len(dev)}
    if args.print_pins:
        print(json.dumps(pins, indent=1))
        return
    if args.out is None or args.out.exists():
        parser.error("--out must be a new directory")
    gate = pilot_gate()
    if gate["training_authorized"] is not True:
        raise SystemExit("configs/model_training.json does not hold training_authorized: true (the gate is closed)")
    if not (0 < args.max_seconds <= PILOT_MAX_SECONDS) or not (1 <= args.max_steps <= gate["max_steps"]):
        parser.error(f"--max-seconds must be in (0, {PILOT_MAX_SECONDS:g}] and --max-steps within the gate's step cap")
    train_source = TrainingSource(train, task=TASK, split="train")
    dev_source = TrainingSource(dev, task=TASK, split="dev")
    check_real_pair(train_source, dev_source)
    binding = _bind_to_approved_data(gate, train_source, dev_source)
    if not binding.get("bound_to_data"):
        raise SystemExit("the gate is not bound to the data pins of this run")
    monitor_indices, monitor_record = monitor_rows(getattr(dev, "records", ()), args.dev_monitor, args.monitor_select)
    device = torch.device(args.device)
    torch.manual_seed(INIT_SEED)
    from_scratch = args.init is None
    model = build_graph_model(graph_id, for_training=from_scratch and graph_id in RESIDUAL_GRAPH_IDS, seed=INIT_SEED)
    if args.init is not None:
        load_state(model, args.init)
    reset = reset_size_channels(model) if args.reset_box_channels else None
    model.to(device).train()
    if args.coarse_loss != "partial":
        loss_fn = DenseDirectionBLoss(kind=args.coarse_loss, box_encoding=args.coarse_box_encoding,
                                      bce_weight=args.bce_weight, iou_weight=args.iou_weight, l1_weight=args.box_l1_weight,
                                      regression_weight=args.regression_weight)
        # describe() is inherited from DirectionBLoss and names that class; the class that ran is recorded beside it
        loss_record = {**loss_fn.describe(), "loss": type(loss_fn).__name__, "dense_form_of": "DirectionBLoss"}
    else:
        loss_fn = build_loss(TASK, bce_weight=args.bce_weight, regression_weight=args.regression_weight)
        loss_record = {"loss": type(loss_fn).__name__, "bce_weight": args.bce_weight,
                       "regression_weight": args.regression_weight}
    loss_record.update(loss_reduction=LOSS_REDUCTION, loss_reduction_note=LOSS_REDUCTION_NOTE)
    optimizer = torch.optim.AdamW(model.parameters(), lr=args.lr, weight_decay=args.weight_decay)
    frames = StillFrames(train, args.data_order_seed, augment=not args.no_augment, skip_unencodable=args.skip_unencodable,
                         pin_draws=args.draw_keys == "epoch")
    policy = None if args.no_augment else build_policy(TASK)
    augment_generator = torch.Generator().manual_seed(args.data_order_seed)
    loader = torch.utils.data.DataLoader(frames, batch_size=args.batch_size, sampler=EpochSampler(len(frames), args.data_order_seed),
                                         num_workers=args.workers, collate_fn=collate, persistent_workers=args.workers > 0,
                                         prefetch_factor=2 if args.workers > 0 else None)
    out = args.out
    (out / "checkpoints").mkdir(parents=True)
    # the box encoding of this run's states, readable before summary.json exists (a killed run leaves checkpoints and this
    # record; coarse_box_b.recorded_box_encoding lists it): audit fix 07/11/2026
    (out / RUN_RECORD).write_text(json.dumps(run_record(args, graph_id), indent=1, sort_keys=True) + "\n")
    log = open(out / "train_log.jsonl", "w")
    checkpoints = []
    started = _now()
    last_checkpoint = started
    status, stop_detail, step, images_seen, baseline = "completed", None, 0, 0, None
    first_losses: list[float] = []
    window: list[float] = []
    component_sum: dict[str, Tensor] = {}
    norm_sum, norm_max = 0.0, None
    streak, last_windows = 0, []
    parameter_stop = None
    skipped_visits, skipped_rows, skipped_by_epoch = 0, set(), Counter()
    empty_batches = 0

    def save(tag: str) -> dict:
        path = out / "checkpoints" / f"{tag}.pt"
        torch.save({k: v.detach().cpu() for k, v in model.state_dict().items()}, path)
        monitor = dev_ap50(model, dev, device, args.coarse_box_encoding, monitor_indices)
        entry = {"tag": tag, "step": step, "images_seen": images_seen, "seconds": _now() - started,
                 "sha256": hashlib.sha256(path.read_bytes()).hexdigest(), "dev_monitor": monitor}
        checkpoints.append(entry)
        print(json.dumps(entry), flush=True)
        return entry

    def parameter_record(where: str) -> dict:
        names = non_finite_names(model)
        return {"detected_at": where, "step": step, "tensors": names[:MAX_REPORTED_TENSORS], "tensors_non_finite": len(names)}

    try:
        for batch in loader:
            elapsed = _now() - started
            if step >= args.max_steps:
                status = "completed"
                break
            if elapsed >= args.max_seconds:
                status, stop_detail = "stopped_time_cap", f"wall-clock cap of {args.max_seconds:g} s reached before step {step + 1}"
                break
            for dropped in batch.dropped:
                skipped_visits += 1
                skipped_rows.add(dropped.index)
                skipped_by_epoch[dropped.epoch] += 1
            if batch.count == 0:
                empty_batches += 1
                if empty_batches >= MAX_EMPTY_BATCHES:
                    status = "stopped_no_encodable_rows"
                    stop_detail = f"{MAX_EMPTY_BATCHES} batches in a row without one row the encoder accepts"
                    break
                continue
            empty_batches = 0
            images, valid, supervision, count = batch.images, batch.valid, batch.supervision, batch.count
            factor = min(1.0, (step + 1) / args.warmup) if args.warmup else 1.0
            if args.lr_schedule == "cosine_time":
                progress = min(1.0, elapsed / args.max_seconds)
                factor *= args.lr_min_factor + (1 - args.lr_min_factor) * 0.5 * (1 + math.cos(math.pi * progress))
            for group in optimizer.param_groups:
                group["lr"] = args.lr * factor
            images = images.to(device, non_blocking=True)
            if policy is not None:
                images = gpu_photometric(images, valid.to(device, non_blocking=True), augment_generator, policy)
            outputs = cold_forward(model, images)
            result = loss_fn(outputs, _supervision_to(supervision, device))
            loss = result.total
            if not torch.isfinite(loss):
                status, stop_detail = "stopped_non_finite", f"non-finite loss at optimiser step {step + 1}"
                break
            optimizer.zero_grad(set_to_none=True)
            loss.backward()
            norm = torch.nn.utils.clip_grad_norm_(model.parameters(), GRAD_CLIP_NORM)
            if not torch.isfinite(norm):
                status, stop_detail = "stopped_non_finite", f"non-finite gradient norm at optimiser step {step + 1}"
                break
            optimizer.step()
            step += 1
            images_seen += count
            value = float(loss.detach())
            if step <= DIVERGENCE_BASELINE_STEPS:
                first_losses.append(value)
                baseline = sum(first_losses) / len(first_losses)
            window.append(value)
            for key, component in result.components.items():
                component_sum[key] = component_sum[key] + component.detach() if key in component_sum else component.detach()
            norm_sum = norm_sum + norm.detach()
            norm_max = norm.detach() if norm_max is None else torch.maximum(norm_max, norm.detach())
            if step % LOG_EVERY == 0:
                n = len(window)
                mean = sum(window) / n
                streak = streak + 1 if baseline and mean > PILOT_DIVERGENCE_FACTOR * baseline else 0
                last_windows = (last_windows + [{"end_step": step, "mean_loss": mean,
                                                 "ratio": mean / baseline if baseline else None}])[-PILOT_DIVERGENCE_EVALUATIONS:]
                row = {"row_version": 2, "step": step, "images": images_seen, "seconds": round(_now() - started, 2),
                       "window_steps": n, "loss": mean, "lr": optimizer.param_groups[0]["lr"],
                       "grad_norm": float(norm_sum) / n, "grad_norm_max": float(norm_max),
                       "components": {k: float(v) / n for k, v in component_sum.items()},
                       "last_step": {"loss": value, "grad_norm": float(norm),
                                     "components": {k: float(v.detach()) for k, v in result.components.items()}}}
                window, component_sum, norm_sum, norm_max = [], {}, 0.0, None
                log.write(json.dumps(row) + "\n")
                log.flush()
                if not parameters_finite(model):
                    parameter_stop = parameter_record("log_interval")
                    status, stop_detail = "stopped_non_finite_parameters", f"non-finite parameters after optimiser step {step}"
                    break
                if streak >= PILOT_DIVERGENCE_EVALUATIONS:
                    status = "stopped_diverged"
                    stop_detail = (f"training loss diverged: the last {PILOT_DIVERGENCE_EVALUATIONS} windows of {LOG_EVERY} steps "
                                   f"all exceed {PILOT_DIVERGENCE_FACTOR:g}x the baseline {baseline:.6g} "
                                   f"(latest window mean {mean:.6g} ending at step {step})")
                    break
            if _now() - last_checkpoint >= args.checkpoint_seconds:
                if not parameters_finite(model):
                    parameter_stop = parameter_record("checkpoint")
                    status, stop_detail = "stopped_non_finite_parameters", f"non-finite parameters after optimiser step {step}"
                    break
                save(f"step_{step:08d}")
                last_checkpoint = _now()
    finally:
        log.close()
    if parameter_stop is None and not parameters_finite(model):      # before the last state is written
        parameter_stop = {**parameter_record("final_save"), "status_before_check": status}
        status, stop_detail = "stopped_non_finite_parameters", f"non-finite parameters after optimiser step {step}"
    final = None
    if parameter_stop is None:
        final = save(f"step_{step:08d}_last")
        torch.save({k: v.detach().cpu() for k, v in model.state_dict().items()}, out / "last_model_state_DEV_ONLY.pt")
    elapsed = _now() - started
    summary = {"task": TASK, "graph_id": graph_id, "argv": sys.argv, "pins": pins, "data": args.data,
               "init": None if args.init is None else {"path": str(args.init),
                                                       "sha256": hashlib.sha256(args.init.read_bytes()).hexdigest()},
               "reset_size_channels": reset, "loss": loss_record, "box_encoding": args.coarse_box_encoding,
               "data_parameters": {"negative_ratio": args.negative_ratio, "coarse_positive_cells": args.coarse_positive_cells,
                                   "coarse_central_radius": args.coarse_central_radius, "coarse_max_box_px": max_box,
                                   "augment": None if args.no_augment else {**policy.describe(), "applied": "gpu_photometric"},
                                   "draw_salt": f"batched{args.data_order_seed}", "rc3_rows": not args.no_rc3_rows,
                                   "draw_keys": args.draw_keys, "draw_key": DRAW_KEY_RECORDS[args.draw_keys],
                                   "skip_unencodable": args.skip_unencodable},
               "optimizer": {"name": "AdamW", "lr": args.lr, "lr_schedule": args.lr_schedule,
                             "lr_min_factor": args.lr_min_factor, "weight_decay": args.weight_decay,
                             "warmup_steps": args.warmup, "grad_clip_norm": GRAD_CLIP_NORM, "batch_size": args.batch_size,
                             "data_order_seed": args.data_order_seed},
               "stop_conditions": {"max_seconds": args.max_seconds, "max_steps": args.max_steps,
                                   "gate_max_steps": gate["max_steps"], "pilot_max_seconds": PILOT_MAX_SECONDS,
                                   "checkpoint_seconds": args.checkpoint_seconds, "workers": args.workers,
                                   "device": args.device,
                                   "divergence": {"factor": PILOT_DIVERGENCE_FACTOR, "evaluations": PILOT_DIVERGENCE_EVALUATIONS,
                                                  "window_steps": LOG_EVERY, "baseline_steps": DIVERGENCE_BASELINE_STEPS,
                                                  "baseline": baseline, "last_streak": streak, "last_windows": last_windows},
                                   "parameter_check": "every log interval, before every checkpoint, before the final save",
                                   "max_empty_batches": MAX_EMPTY_BATCHES},
               "result": {"status": status, "stop_detail": stop_detail, "steps": step, "images_seen": images_seen,
                          "epochs": images_seen / len(train), "seconds": elapsed,
                          "images_per_second": images_seen / max(elapsed, 1e-9),
                          "checkpoints": checkpoints, "last": final,
                          "last_good_checkpoint": checkpoints[-1] if checkpoints else None,
                          "non_finite_parameters": parameter_stop,
                          "unencodable_rows": {"policy": "skip" if args.skip_unencodable else "raise",
                                               "skipped_visits": skipped_visits, "distinct_rows": len(skipped_rows),
                                               "by_epoch": {str(e): n for e, n in sorted(skipped_by_epoch.items())}}},
               "monitor": monitor_record, "status_precedence": list(STATUS_PRECEDENCE), "log_rows": LOG_ROWS,
               "guards_not_kept": list(GUARDS_NOT_KEPT),
               "gate": {"config_sha256": gate["config_sha256"], **binding}, "decision": DECISION,
               "public_data_code_sha256": code, "training_code_sha256": training_code, "product_weights": False,
               "scope": "PUBLIC_DATA_DEVELOPMENT; dev-only weights; closes no gate"}
    (out / "summary.json").write_text(json.dumps(summary, indent=1, sort_keys=True, default=str) + "\n")
    print(json.dumps({"status": status, "steps": step, "images_seen": images_seen,
                      "images_per_second": summary["result"]["images_per_second"],
                      "last_monitor": None if final is None else final["dev_monitor"]}, default=str))


if __name__ == "__main__":
    main()
