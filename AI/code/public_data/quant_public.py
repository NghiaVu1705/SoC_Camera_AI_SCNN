r"""INT8 chain of the public-round dev models (07/11/2026): QAT fake-quant models, calibration on train rows, INT8
measurement with the FP32 meters, exact parity against the integer backend, Parity B statistics and the bundle.

Owner request of 07/11/2026 (chat), task 2: "Tích hợp quy trình QAT (Quantization-Aware Training) cho mô hình Coarse
mới và các mô hình đã duyệt (Plate, OCR, Helmet). Đảm bảo toàn bộ phép tính toán học số nguyên (S8/S16) khớp 100% với
backend số nguyên SCNN (software/hardware/ oracle). Xuất file trọng số INT8 (.bin / .hex) và bảng hệ số tỉ lệ."

* The fake-quant model is ``software.training.qat_model.QATGraphModel`` unchanged: evaluated in float64 every tensor is
  bit-identical to the integer backend; ``parity`` checks that against ``int8_bundle.IntegerExecutor`` (and, for the v1
  graphs, also against ``software.ml.model.IntegerGraphModel`` through ``software.training.export.make_integer_model``).
* Calibration follows docs/Specification.md B3.5 on TRAIN rows only (``internal_train``): EMA 0.9 of the batch max-abs,
  ROI graphs 4 batches of 16 crops, the stateful coarse graph one frame per forward (64 frames, each a cold start as in
  training with ``--sequence-frames 1`` and in the FP32 evaluation). The rows are the first N of the role by
  sha256('subset|'+sample_id), the deterministic subset rule of ``PublicDataset``.
* ``Float64Model`` runs a QAT model in float64 behind the FP32 call signature, so the meters of ``evaluate_public``
  measure exactly the integer arithmetic (the QAT float32 training mode can leave it when a conv partial sum passes 2**24).
* The QAT fine-tune (gradient steps through the fake quantisers, STE) is ``qat_finetune``: CPU only (the requant
  products are formed in float64), the same loss as the FP32 run, AdamW, gradient clip 1.0, activation observers keep
  tracking the train batches, DEV selection, and the run's gate rules: it refuses to start unless
  ``configs/model_training.json`` holds ``training_authorized: true`` bound to the data in use (opened only for the run by
  the caller's gate script, like every public-round training) and stops at ``max_seconds`` <= 1800. The frozen
  ``software.training.loop.Trainer`` keeps refusing QAT models (DEC-10); this runner exists because the owner asked for
  QAT on 07/11/2026, and its summary records that request.

Hardware is parked: everything here is HOST arithmetic, the bundle is ``CANDIDATE_UNQUALIFIED`` and B11 stays OPEN.

Audit fix 07/11/2026 (pre-commit audit of 6b6cbbaa; the commit itself stays the as-run record). What changed, by finding:

* F20 / F59, determinism. ``bundle.bin`` (its ``meta.json``) carries content-defining fields only: graph id and digest,
  task, head policy, scales, decode metadata, source and QAT state SHA-256, the calibration RULE (split name, row counts,
  dataset pins, batch) and ``scales_source`` ("PTQ calibration", or "observer EMA at the selected fine-tune step" for a
  fine-tuned directory, whose scales no longer derive from the 64 calibration rows). No stopwatch, no host path, no code
  identity: two calibrations of the same weights and rows, and the same QAT directory under two paths, give the same
  ``bundle.bin``. Paths, times, the full calibration and fine-tune records, the per-file code identity of the run, the
  bias-clamp counts and the split of the golden inputs go to ``manifest.json``, outside ``bundle.bin``.
* F15, code identity. Every output of this module (calibration record, fine-tune summary, INT8 evaluation, parity report,
  bundle manifest, verify report) carries ``code_identity``: per-file SHA-256 of ``software/public_data/*.py``,
  ``software/training/*.py`` (the frozen QAT model, quantiser and gates) and ``software/ml/integer_ops.py`` / ``model.py``,
  taken when the command starts (the format of ``public_data_code_sha256`` in the training summaries).
* F3, box encoding. The encoding of a coarse model is not inside its state file. ``calibrate`` resolves it with
  ``coarse_box_b.resolve_box_encoding`` (the record next to the source state wins, a contradicting ``--box-encoding`` is
  refused, a state with no record needs the flag); ``bundle_entry``, ``evaluate_int8`` and ``run_finetune`` refuse a coarse
  record that does not name it, and ``bundle_entry`` / ``evaluate_int8`` refuse a record that contradicts the source run's
  summary; ``verify`` compares the decode block of the bundle with the QAT source (box encoding, head units, channel
  meaning) and records ``box_encoding_check`` (a contradiction with the source run fails its verdict).
* F16, FP32 control. The FP32 side of an INT8-vs-FP32 comparison is the PRE-FINE-TUNE source state of the record
  (``fp32_source_state``), its file hash is checked against ``source_state_sha256`` before it is loaded, and for a
  fine-tuned directory the parity report adds ``fp32_master_vs_int8`` (the FP32 relaxation of the same master weights),
  which isolates the quantisation error from the training drift.
* F17, bias clamp. ``bias_clamp_report`` counts the S32 bias codes that the frozen quantiser clamps silently (per bias
  tensor and per channel, heads included) and the channels whose bias plus the largest accumulator their weights allow can
  leave S32; the counts are recorded in ``qat_record.json``, the verify report and the manifest, and ``bundle_entry``
  refuses a model with any of them unless ``--allow-bias-clamp`` is given (recorded).
* F18, fine-tune guards. ``qat_finetune`` keeps the gate, the data pins, the step and 1,800 s caps and the non-finite stop,
  but not every guard of the frozen ``Trainer``: ``QAT_GUARDS_KEPT`` / ``QAT_GUARDS_NOT_KEPT`` list both and every summary
  records them next to the stop conditions.
* F19, common unit. One rule, ``check_head_policy``: a raw-S32 argmax head (helmet, OCR) needs ``per_tensor``; ``per_channel``
  is for plate and coarse only. It is applied by ``to_qat``, ``Float64Model`` (every INT8 measurement), ``evaluate_int8``,
  ``fp32_vs_int8`` and ``bundle_entry``.
* F21, units. Under the log box encoding the frozen meter's ``box_w_mae_px`` / ``box_h_mae_px`` are |delta ln(side/stride)|
  x stride, not pixels; the fine-tune summary labels them (``box_size_error_unit``) and carries ``metric_notes``.
* F22 / F54, test split. Golden vectors and verify inputs come from ``internal_validation`` by default; ``public_test`` is
  read only with ``--allow-test-split``; the split, dataset pins and row counts are recorded in ``golden_index.json``,
  ``manifest.json`` and the verify report.
* F14 / F31 / F23 / F25 / C3, verification. ``verify`` checks every model of the bundle (a partial verify needs
  ``--partial`` and is recorded as incomplete), compares the golden input / head / P4-state files with their SHA-256 in
  ``golden_index.json``, compares ``meta.json`` (task, head policy, scales, preprocessing, decode block with the head units,
  state hashes) with the QAT source, asserts the cold / warm flags of the P4 chain, runs the official integer backend as a
  distinct ``compared`` / ``skipped`` / ``not_applicable`` state (only the identity refusal of the release numeric package
  is a skip, with its real message), spot-checks one warm frame against the scalar reference models, reports the
  clamp-hit counts per node of the warm chain (an arithmetic statistic, not a quality measure) and exits non-zero when any
  check fails or the official check is skipped (``--allow-official-skip``, recorded).
* F33, identity of injected models. ``evaluate_int8`` passes ``weights=`` to the ``evaluate_public`` meters, so every inner
  report names what actually ran (``int8_qat_float64`` with the QAT state and scales hashes, or ``fp32_source_state``).
* Second pass of the audit fix (07/11/2026, after the independent review of the first pass). ``parity`` reads ``public_test``
  only with ``--allow-test-split`` like ``bundle`` and ``verify`` (the split and the flag are in its report); ``bundle``
  refuses a model none of whose golden rows can be encoded before it writes a file (such a bundle would fail ``verify``);
  ``verification_rows`` and ``labelled_metrics`` are pure functions, so that their rules are tested directly.
"""
from __future__ import annotations

import argparse
import copy
import hashlib
import json
import math
import sys
import time
from pathlib import Path
from typing import Any, Sequence

import numpy as np
import torch
from torch import Tensor, nn

from software.ml.dev_graphs import graph_sha256
from software.ml.model import FrameContext
from software.training.export import export_integer_layers
from software.training.qat_model import QATGraphModel

from .coarse_box_b import BOX_ENCODINGS, ENCODING_RECORDS, resolve_box_encoding
from .coarse_graphs import build_graph_model
from .dataset import ROLES, PublicDataset
from .encoders import EncodeError
from .int8_bundle import CONV_OPS, RESERVED_META_KEYS, IntegerExecutor, compare_arrays, json_bytes
from .train_public import load_state, resolve_graph

CALIBRATION_ROWS = {"perception_coarse": 64, "helmet_roi96": 64, "plate_roi128x192": 64, "ocr_line32x160": 64}
CALIBRATION_BATCH = 16
OFFICIAL_BACKEND_GRAPHS = ("perception_coarse_dev_v1", "helmet_roi96_dev_v1", "plate_roi128x192_dev_v1",
                           "ocr_line32x160_dev_v1")
OWNER_REQUEST = ("07/11/2026 chat: QAT for the new coarse model and the accepted plate, OCR, helmet models; integer "
                 "arithmetic must match the SCNN integer backend; export INT8 weights (.bin/.hex) and scale tables")
TEST_SPLIT = "public_test"
ARGMAX_HEAD_TASKS = ("ocr_line32x160", "helmet_roi96")   # decoders that take argmax on the raw S32: one common unit
SCALES_SOURCE_PTQ = "PTQ calibration"
SCALES_SOURCE_FINETUNE = "observer EMA at the selected fine-tune step"
# Calibration fields that define the scales (and so may enter bundle.bin); 'built' (a path) and 'seconds' (a stopwatch) may not.
CALIBRATION_META_FIELDS = ("split", "rule", "requested", "used", "skipped", "batch", "stateful_frames_cold", "records_sha256",
                           "splits_sha256", "membership_sha256")
ML_CODE_FILES = ("integer_ops.py", "model.py")
# ValueError messages of software.ml that mean "the release numeric package does not admit this tree" (file or source
# identity, set, graph): the only refusals of the official integer backend that may be reported as a skipped comparison.
OFFICIAL_ADMISSION_REFUSALS = frozenset({
    "DEV_FILE_IDENTITY", "DEV_FILE_SCHEMA", "DEV_NUMERIC_PACKAGE_SET", "DEV_NUMERIC_PACKAGE_DUPLICATE",
    "DEV_NUMERIC_PACKAGE_IDENTITY", "DEV_NUMERIC_SOURCE_IDENTITY", "DEV_GRAPH_IDENTITY", "DEV_FROZEN_SOURCE_IDENTITY"})
NUMERIC_CONTRACT = ("docs/Specification.md B1.2/B2.3: S8 activations, i1 OIHW weights, <i4 bias, U24 M, shift 0..55, RNE on "
                    "magnitude, ADD two rescales then one S8 clamp, LIF S16 leak old>>3, raw S32 heads")
QAT_DECISION = ("QAT fine-tune requested by the owner on 07/11/2026; the frozen Trainer refuses QAT models (DEC-10), so this "
                "runner keeps the gate, the data pins and the caps but not every guard of the Trainer: see guards_not_kept")
QAT_GUARDS_KEPT = (
    "gate: configs/model_training.json holds the JSON literal training_authorized: true (software.training.loop.pilot_gate), "
    "tested before any data is touched and before the output directory exists",
    "data pins: _bind_to_approved_data must report bound_to_data (the approved split and annotation manifest pins match "
    "the data in use)",
    "train and dev from one adapter with no shared sample or group (check_real_pair); TrainingSource refuses a record "
    "whose role is not the source's split, so a test role is never read",
    "steps within the gate's step cap; 0 < max_seconds <= PILOT_MAX_SECONDS (1,800 s), tested before every step",
    "a non-finite loss or clipped gradient norm stops the run before the optimiser step (stopped_non_finite)",
    "outputs go to a new directory (never overwritten)")
QAT_GUARDS_NOT_KEPT = (
    "mandatory divergence stop (Trainer: divergence_factor <= 10 over 3 windows after a baseline of the first 10 steps; "
    "here none: the run ends at max_steps, at the time cap or at a non-finite loss)",
    "eval_every <= PILOT_EVAL_EVERY_MAX (16): the DEV evaluation interval is the caller's (command line default 500)",
    "pilot batch size of the task and accumulation_steps == 1 (Trainer: batch_size <= pilot_task_limits(task)['batch_size']; "
    "here the caller's batch size, the coarse task is fixed to 1)",
    "train-data audit of Trainer._audit_train_data: no positive-only BCE refusal and no label-provenance record (the "
    "per-sample machine_draft refusal of TrainingSource still applies)",
    "finite-parameter check after each optimiser step (the quantiser of the next forward raises QAT_NONFINITE_WEIGHT / "
    "QAT_NONFINITE_BIAS instead of the run ending with a status)",
    "a step without supervised elements is not skipped (the Trainer makes no optimiser step and reports it)",
    "type(model) is DevGraphModel scope check (DEC-10: the Trainer refuses QAT models; this runner exists for the owner's QAT request)",
    "AdmissionChanged identity check, resume and the cumulative clock across resumes (no resume: every run starts in a new directory)")
LOG_BOX_UNIT_NOTE = ("under the log box encoding box_w_mae_px / box_h_mae_px are |delta ln(side / stride)| x stride on the size "
                     "channels (the frozen CoarseMeter multiplies a log-space error by the stride), NOT letterboxed pixels; "
                     "the selection metric (objectness_f1_macro) ignores box quality")


class PolicyRefusal(ValueError):
    """A rule of this module refuses the request (head policy, split, incomplete verification, bias bound, missing box
    encoding); the command line turns it into a usage error."""


def sha256_file(path: str | Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def code_identity() -> dict[str, Any]:
    """Per-file SHA-256 of the code that runs an INT8 command, as it is on disk now (audit fix 07/11/2026, F15): every
    ``software/public_data/*.py``, every ``software/training/*.py`` (frozen QAT model, quantiser, gates) and the integer
    operators and model of ``software/ml``. Same layout as ``public_data_code_sha256`` / ``training_code_sha256`` of the
    training summaries; the commands take it when they start (the code the process imported)."""
    root = Path(__file__).resolve().parents[2]
    return {"public_data_code_sha256": {p.name: sha256_file(p) for p in sorted(Path(__file__).resolve().parent.glob("*.py"))},
            "training_code_sha256": {p.name: sha256_file(p) for p in sorted((root / "software/training").glob("*.py"))},
            "ml_code_sha256": {name: sha256_file(root / "software/ml" / name) for name in ML_CODE_FILES}}


def finite_json(value: Any) -> Any:
    """``value`` with every non-finite float replaced by None (the manifest is written with ``allow_nan=False``)."""
    if isinstance(value, float) and not math.isfinite(value):
        return None
    if isinstance(value, dict):
        return {str(key): finite_json(item) for key, item in value.items()}
    if isinstance(value, (list, tuple)):
        return [finite_json(item) for item in value]
    return value


HEAD_POLICIES = ("per_tensor", "per_channel")


def check_head_policy(task: str, head_policy: str, where: str = "") -> None:
    """The common-unit rule (audit fix 07/11/2026, F19): the decoders of helmet and OCR take argmax on the raw S32
    accumulators, which is only meaningful when every head channel has the same real unit, so their heads must use
    ``per_tensor``; ``per_channel`` is for the plate and coarse heads (real-valued decoders). ``where`` prefixes the message."""
    if head_policy not in HEAD_POLICIES:
        raise ValueError(f"{where}head_policy must be one of {HEAD_POLICIES}")
    if task in ARGMAX_HEAD_TASKS and head_policy != "per_tensor":
        raise PolicyRefusal(f"{where}an argmax head on raw S32 needs one common unit (head_policy per_tensor), "
                            f"got {head_policy} for {task}")


def record_box_encoding(record: dict, where: str = "qat_record.json") -> str | None:
    """Box encoding of a QAT record: a coarse record must name it (audit fix 07/11/2026, F3: the state file does not, and
    a wrong default turns every size channel into garbage without any error); other tasks have none."""
    if record["task"] != "perception_coarse":
        return None
    value = record.get("box_encoding")
    if value not in BOX_ENCODINGS:
        raise PolicyRefusal(f"{where}: a coarse QAT record must name its box encoding ({' or '.join(BOX_ENCODINGS)}), "
                            f"got {value!r}")
    return value


def resolve_encoding_checked(state: str | Path | None, requested: str | None) -> tuple[str, dict]:
    """``coarse_box_b.resolve_box_encoding`` with its ValueError (a value that contradicts the record next to ``state``,
    or a record that names an unknown encoding) raised as ``PolicyRefusal``."""
    try:
        return resolve_box_encoding(state, requested)
    except ValueError as error:
        raise PolicyRefusal(str(error)) from error


def box_encoding_check(record: dict) -> dict[str, Any]:
    """The box encoding of a coarse QAT record against the summary next to its source state (audit fix 07/11/2026, F3):
    ``contradicts_source_run`` is True (with the ``refusal`` text) when the run that trained the source state recorded the
    other encoding; ``source_state_check`` says whether a record was found there (``record``) or none (``argument``)."""
    encoding = record_box_encoding(record)
    check: dict[str, Any] = {"box_encoding": encoding, "contradicts_source_run": False}
    if encoding is not None:
        try:
            _, source = resolve_encoding_checked(record["source_state"], encoding)
        except PolicyRefusal as error:
            return {**check, "contradicts_source_run": True, "refusal": str(error)}
        check.update(source_state_check=source["source"], source_state_record=source["record"])
    return check


def resolve_calibration_encoding(state: str | Path, requested: str | None) -> tuple[str, dict]:
    """Box encoding for ``calibrate --task perception_coarse`` and where it came from (``coarse_box_b.resolve_box_encoding``
    provenance). The record next to ``state`` (the run's summary.json or direction_b_options.json, or a qat_record.json) wins; a ``requested`` value that
    contradicts it is refused (``PolicyRefusal``); a state with no record needs ``requested``, because the value becomes the
    decode contract of the bundle and a silent default would be a guess (audit fix 07/11/2026, F3)."""
    encoding, provenance = resolve_encoding_checked(state, requested)
    if provenance["source"] == "default_no_record":
        raise PolicyRefusal(f"no record ({', '.join(ENCODING_RECORDS)}) next to {state} says how its box sizes are encoded: pass "
                            f"--box-encoding {' or '.join(BOX_ENCODINGS)} (it becomes the decode contract of the bundle)")
    return encoding, provenance


def check_split_policy(split: str, allow_test_split: bool, where: str) -> None:
    """The held-out role is read only on purpose (audit fix 07/11/2026, F22 / F54): golden vectors and verify inputs are
    arithmetic checks that need no test image, so ``public_test`` needs ``allow_test_split``."""
    if split not in ROLES:
        raise PolicyRefusal(f"{where}: unknown role {split!r} (one of {ROLES})")
    if split == TEST_SPLIT and not allow_test_split:
        raise PolicyRefusal(f"{where}: the held-out role {TEST_SPLIT} is read only with --allow-test-split (its images belong "
                            "to the single final measurement; an arithmetic check does not need them)")


class PerChannelHeadQAT(QATGraphModel):
    """``QATGraphModel`` whose raw heads (``requant: false`` convs) use one int8 weight scale per OUTPUT CHANNEL.

    The frozen policy gives every head one weight scale, so a channel whose weights are much smaller than the largest
    head channel keeps few levels (plate corners: peak codes 34-61 of 127 next to objectness 127). The integer
    arithmetic is unchanged (the head stays a raw S32 conv accumulator, weights i1, bias <i4); only the real value of
    one accumulator step becomes per channel, which the numeric package already records per channel
    (``heads/<id>/real_scale`` is a list). ``trace.units[head]`` is then a float64 array [C]; ``forward`` multiplies
    each channel by its unit, so the losses and meters see real units as before."""

    numeric_status = {**QATGraphModel.numeric_status, "head_weight_scale": "per output channel"}

    def _conv(self, node, module, code, in_scale):
        if node["requant"]:
            return super()._conv(node, module, code, in_scale)
        from torch.nn import functional as F
        from software.ml.integer_ops import S32_MAX
        from software.training.quant import quantise_conv_parameters
        conv = module.conv
        quant = quantise_conv_parameters(conv.weight, conv.bias, in_scale, per_tensor=False)
        accumulator = F.conv2d(code, quant.weight.to(code.dtype), quant.bias.to(code.dtype), conv.stride, conv.padding,
                               1, conv.groups)
        if bool(accumulator.detach().abs().amax() > S32_MAX):
            raise OverflowError("QAT_ACC_OVERFLOW")
        return accumulator, accumulator, quant.unit.detach().numpy().copy()

    def forward(self, x, *, state=None, frame=None, zero_spike_ablation: bool = False):
        from software.ml.model import ForwardResult
        trace = self.forward_codes(x, state=state, frame=frame, zero_spike_ablation=zero_spike_ablation)
        outputs = {}
        for name, code in trace.heads.items():
            unit = trace.units[name]
            if np.ndim(unit):
                unit = torch.as_tensor(np.asarray(unit, dtype=np.float64), dtype=code.dtype, device=code.device).view(1, -1, 1, 1)
            outputs[name] = code * unit
        if self.semantic_task_id == "ocr_line32x160":
            outputs["ctc_logits_tnc"] = outputs["ctc_head"].squeeze(2).permute(2, 0, 1)
        return ForwardResult(outputs, trace.state, trace.state_stats)

    @torch.no_grad()
    def integer_parameters(self):
        from software.training.qat_model import IntegerParameters
        from software.training.quant import quantise_conv_parameters
        base = super().integer_parameters()
        layers, scales = dict(base.layers), dict(base.scales)
        for node in self.graph["layers"]:
            if node["op"] in ("conv2d", "conv2d_spike_accumulate") and not node["requant"]:
                in_scale = scales[node["inputs"][0]]
                module = self.nodes[node["name"]]
                quant = quantise_conv_parameters(module.conv.weight, module.conv.bias, in_scale, per_tensor=False)
                layers[node["name"]] = {"weights": quant.weight.numpy().astype(np.int64)}
                if node["bias"]:
                    layers[node["name"]]["bias"] = quant.bias.numpy().astype(np.int64)
                scales[node["output"]] = quant.unit.numpy().copy()
        return IntegerParameters(layers, scales)


def head_units(units: Any, channels: int) -> list[float]:
    """Real value of one accumulator step for every channel of a head (a scalar unit is repeated)."""
    values = np.asarray(units, dtype=np.float64).reshape(-1)
    return [float(v) for v in (np.repeat(values, channels) if values.size == 1 else values)]


def jsonable_scales(scales: dict) -> dict:
    return {k: (float(v) if np.ndim(v) == 0 else [float(x) for x in np.asarray(v).reshape(-1)]) for k, v in scales.items()}


@torch.no_grad()
def bias_clamp_report(qat: QATGraphModel) -> dict[str, Any]:
    """S32 bias clamps of the integer export of ``qat`` (audit fix 07/11/2026, F17).

    The frozen ``quantise_conv_parameters`` stores ``round(bias / unit)`` clamped to S32 without any error, with
    ``unit = weight scale x input scale``. A channel whose weights are tiny (the all-zero rows that ``--reset-box-channels``
    writes, a channel that never trained) has a tiny unit, its true bias code lies far above S32 and the exported bias is
    silently wrong, while QAT and executor use the same wrong value (exact parity cannot see it). This recomputes the
    unclamped codes of every conv bias of the graph, raw heads with the policy of the model (one common unit per tensor,
    or one unit per channel for ``PerChannelHeadQAT``), and reports per bias tensor and channel the codes the clamp changed
    (``clamped``) and the channels whose bias code plus the largest accumulator their quantised weights allow (128 x sum|w|
    for S8 inputs, 1 x sum|w| for spikes) can leave S32 (``bound_exceeded``, a superset of ``clamped``): the static form of
    the config's 'INT32 perchannel learned-weight+bias bound' check. Needs calibrated scales."""
    from software.ml.integer_ops import S32_MAX, S32_MIN
    from software.training.quant import quantise_weight
    scales = qat.integer_parameters().scales
    per_channel_heads = isinstance(qat, PerChannelHeadQAT)
    layers: dict[str, Any] = {}
    clamped_total = head_clamped = bound_total = 0
    worst = 0.0
    for node in qat.graph["layers"]:
        if node["op"] not in CONV_OPS or not node["bias"]:
            continue
        head = not node["requant"]
        per_tensor = head and not per_channel_heads
        conv = qat.nodes[node["name"]].conv
        codes, weight_scale = quantise_weight(conv.weight, per_tensor=per_tensor)
        unit = weight_scale * scales[node["inputs"][0]]
        ideal = torch.round(conv.bias.detach().to(torch.float64) / unit)
        reach = codes.abs().sum(dim=(1, 2, 3)) * (1.0 if node["op"] == "conv2d_spike_accumulate" else 128.0)
        clamped = (ideal < S32_MIN) | (ideal > S32_MAX)
        bound = clamped | (ideal.abs() + reach > S32_MAX)
        layers[node["name"]] = {"head": head, "weight_scale": "per_tensor" if per_tensor else "per_channel",
                                "channels": int(ideal.numel()), "clamped": int(clamped.sum()),
                                "clamped_channels": [int(i) for i in torch.nonzero(clamped).flatten()],
                                "bound_exceeded": int(bound.sum()),
                                "bound_exceeded_channels": [int(i) for i in torch.nonzero(bound).flatten()]}
        clamped_total += int(clamped.sum())
        head_clamped += int(clamped.sum()) if head else 0
        bound_total += int(bound.sum())
        worst = max(worst, float(ideal.abs().max()) / S32_MAX)
    return {"rule": "round(bias / (weight scale x input scale)) clamped to S32 by the frozen quantiser; bound: |code| + "
                    "worst-case |accumulator| must stay inside S32", "layers": layers, "total_clamped": clamped_total,
            "head_clamped": head_clamped, "total_bound_exceeded": bound_total, "worst_bias_over_s32_max": worst}


def compact_bias_clamps(report: dict) -> dict:
    """Totals of a ``bias_clamp_report`` and the layers that have a clamp or a bound violation (manifest / verify report)."""
    return {"total_clamped": report["total_clamped"], "head_clamped": report["head_clamped"],
            "total_bound_exceeded": report["total_bound_exceeded"],
            "worst_bias_over_s32_max": report["worst_bias_over_s32_max"],
            "bias_tensors": len(report["layers"]),
            "layers_with_findings": {name: layer for name, layer in report["layers"].items() if layer["bound_exceeded"]}}


def load_fp32(task: str, state: str | Path, graph: str | None = None) -> nn.Module:
    model = build_graph_model(resolve_graph(task, graph))
    load_state(model, Path(state))
    return model.eval()


def load_fp32_source(record: dict) -> tuple[nn.Module, dict[str, str]]:
    """FP32 model of the PRE-FINE-TUNE source state of a QAT record, and its identity (audit fix 07/11/2026, F16).

    The record keeps ``source_state`` (the FP32 file the QAT model started from) also after a fine-tune, whose master weights
    have moved away from it, so this is ``fp32_source_state``, not 'the master weights'. The file's SHA-256 must equal the
    record's ``source_state_sha256``: a replaced or edited file is refused (``PolicyRefusal``) instead of silently changing
    the control."""
    state = Path(record["source_state"])
    digest = sha256_file(state)
    if digest != record["source_state_sha256"]:
        raise PolicyRefusal(f"FP32_SOURCE_STATE_DIFFERS_FROM_RECORD: {state.name} has sha256 {digest}, the record says "
                            f"{record['source_state_sha256']}")
    return load_fp32(record["task"], state, record["graph_id"]), {"kind": "fp32_source_state", "state_sha256": digest}


class MasterWeightsFP32(nn.Module):
    """The FP32 relaxation of the master weights of a QAT model (``QATGraphModel.forward_fp32``) behind the FP32 call
    signature: for a fine-tuned directory, the FP32 control that shares the INT8 model's weights (audit fix 07/11/2026, F16)."""

    def __init__(self, qat: QATGraphModel) -> None:
        super().__init__()
        self.qat = qat
        self.graph, self.graph_id, self.graph_sha256 = qat.graph, qat.graph_id, qat.graph_sha256
        self.semantic_task_id, self.has_state = qat.semantic_task_id, qat.has_state

    def forward(self, x: Tensor, **kwargs: Any):
        return self.qat.forward_fp32(x, **kwargs)


def to_qat(model: nn.Module, momentum: float = 0.9, head_policy: str = "per_tensor") -> QATGraphModel:
    """QAT model with the FP32 master weights of ``model`` (any dev graph: v1, v2, A90, A95); ``head_policy``
    "per_channel" gives ``PerChannelHeadQAT``. The common-unit rule applies (``check_head_policy``: helmet and OCR heads
    are argmax-on-raw-S32 heads and stay ``per_tensor``)."""
    check_head_policy(model.semantic_task_id, head_policy)
    cls = PerChannelHeadQAT if head_policy == "per_channel" else QATGraphModel
    return cls.from_dev_model(model, observer_momentum=momentum).eval()


def cold_frame(index: int, tag: str = "int8") -> FrameContext:
    return FrameContext(epoch=f"{tag}{index}", frame_id=0, pts_ns=0, reset_reason="cold_each_frame_as_trained")


class Float64Model(nn.Module):
    """A QAT model evaluated in float64 (exact integer arithmetic) behind the FP32 call signature."""

    def __init__(self, qat: QATGraphModel) -> None:
        super().__init__()
        check_head_policy(qat.semantic_task_id, "per_channel" if isinstance(qat, PerChannelHeadQAT) else "per_tensor",
                          "Float64Model: ")
        self.qat = qat
        self.graph, self.graph_id, self.graph_sha256 = qat.graph, qat.graph_id, qat.graph_sha256
        self.semantic_task_id, self.has_state = qat.semantic_task_id, qat.has_state

    def forward(self, x: Tensor, **kwargs: Any):
        if self.qat.update_scales:
            raise RuntimeError("QAT scales must be frozen for an INT8 measurement")
        return self.qat(x.to(torch.float64), **kwargs)


def read_rows(task: str, built: str | Path, split: str, n: int, *, cache_dir: str | Path | None = None,
              target_options: dict | None = None) -> tuple[list[Tensor], dict]:
    """Input tensors of the first ``n`` rows of a role (subset rule of PublicDataset, no label is read); unencodable rows
    are skipped and counted. The identity names the built directory, role, rule, row counts and the dataset pins, so that
    an output can say which rows its inputs came from (audit fix 07/11/2026, F22 / F54)."""
    data = PublicDataset(built, task, split, cache_dir=cache_dir, max_items=n, **(target_options or {}))
    tensors, skipped = [], 0
    for index in range(len(data)):
        try:
            tensors.append(data[index].sample.image_chw)
        except EncodeError:
            skipped += 1
    identity = {"built": str(data.built_dir), "split": split, "rule": "first N by sha256('subset|'+sample_id)",
                "requested": n, "used": len(tensors), "skipped": skipped, "records_sha256": data.config["records"]["sha256"],
                "splits_sha256": data.config["splits"]["sha256"], "membership_sha256": data.membership_sha256}
    return tensors, identity


def calibration_rows(task: str, built: str | Path, n: int, *, cache_dir: str | Path | None = None,
                     target_options: dict | None = None) -> tuple[list[Tensor], dict]:
    """Input tensors of the first ``n`` train rows (subset rule of PublicDataset); unencodable rows are skipped."""
    return read_rows(task, built, "internal_train", n, cache_dir=cache_dir, target_options=target_options)


@torch.no_grad()
def calibrate_rows(qat: QATGraphModel, tensors: Sequence[Tensor], batch: int = CALIBRATION_BATCH) -> dict[str, float]:
    """Fit every activation observer on train tensors (float64, EMA of the batch max-abs) and freeze the scales."""
    if not tensors:
        raise ValueError("no calibration rows")
    qat.reset_observers()
    previous, qat.update_scales = qat.update_scales, True
    try:
        if qat.has_state:
            for index, x in enumerate(tensors):
                qat.forward_codes(x[None].to(torch.float64), state=None, frame=cold_frame(index, "calibration"))
        else:
            for start in range(0, len(tensors), batch):
                qat.forward_codes(torch.stack(list(tensors[start:start + batch])).to(torch.float64))
    finally:
        qat.update_scales = previous
    return qat.integer_parameters().scales


def save_qat(out_dir: str | Path, qat: QATGraphModel, record: dict) -> dict[str, str]:
    """``qat_state.pt`` (master weights + observers), ``scales.json`` and ``qat_record.json`` in a new directory. The
    record also carries ``bias_clamps`` (``bias_clamp_report`` of the saved state, audit fix 07/11/2026, F17); the scales
    are taken first, so an uncalibrated model leaves no directory behind."""
    out = Path(out_dir)
    scales = jsonable_scales(qat.integer_parameters().scales)
    clamps = bias_clamp_report(qat)
    out.mkdir(parents=True, exist_ok=False)
    torch.save(qat.state_dict(), out / "qat_state.pt")
    (out / "scales.json").write_text(json.dumps(scales, indent=1, sort_keys=True) + "\n")
    full = {**record, "graph_id": qat.graph_id, "graph_sha256": qat.graph_sha256, "bias_clamps": clamps,
            "qat_state_sha256": sha256_file(out / "qat_state.pt"), "scales_sha256": sha256_file(out / "scales.json")}
    (out / "qat_record.json").write_text(json.dumps(full, indent=1, sort_keys=True, default=str) + "\n")
    return {"qat_state.pt": full["qat_state_sha256"], "scales.json": full["scales_sha256"]}


def read_qat_record(qat_dir: str | Path) -> dict:
    """``qat_record.json`` of a QAT directory, after ``qat_state.pt`` matched the hash the record holds."""
    qat_dir = Path(qat_dir)
    record = json.loads((qat_dir / "qat_record.json").read_text())
    if sha256_file(qat_dir / "qat_state.pt") != record["qat_state_sha256"]:
        raise ValueError("qat_state.pt differs from its record")
    return record


def load_qat(qat_dir: str | Path) -> tuple[QATGraphModel, dict]:
    qat_dir = Path(qat_dir)
    record = read_qat_record(qat_dir)
    model = to_qat(build_graph_model(record["graph_id"]), record.get("observer_momentum", 0.9),
                   record.get("head_policy", "per_tensor"))
    model.load_state_dict(torch.load(qat_dir / "qat_state.pt", map_location="cpu", weights_only=True))
    return model.eval(), record


def input_codes(x: Tensor) -> np.ndarray:
    """S8 CHW codes of a loader tensor ((U8 - 128) / 128): exactly U8 - 128."""
    codes = torch.round(x.to(torch.float64) * 128.0)
    if not bool(((codes >= -128) & (codes <= 127)).all()) or not torch.equal(codes / 128.0, x.to(torch.float64)):
        raise ValueError("input is not on the loader grid")
    return codes.numpy().astype(np.int8)


@torch.no_grad()
def parity_qat_vs_executor(qat: QATGraphModel, tensors: Sequence[Tensor], *, layers: dict | None = None,
                           warm_chain: bool = True) -> dict[str, Any]:
    """QAT float64 (trace) against ``IntegerExecutor`` on the exported layers: every node output, conv accumulator,
    head and P4 state, element by element. A stateful graph runs the tensors as one frame chain: the first frame cold,
    each later frame warm with the state committed by the previous one (both sides), and, when ``warm_chain`` is False,
    every frame cold."""
    layers = export_integer_layers(qat) if layers is None else layers
    executor = IntegerExecutor(qat.graph, layers)
    samples, qat_state, int_state = [], None, None
    for index, x in enumerate(tensors):
        codes = input_codes(x)
        frame = FrameContext(epoch="parity", frame_id=index, pts_ns=(index + 1) * 33_333_333) if qat.has_state else None
        if qat.has_state and not warm_chain:
            frame, qat_state, int_state = cold_frame(index, "parity"), None, None
        trace = qat.forward_codes(torch.from_numpy(codes.astype(np.float64) / 128.0)[None], state=qat_state, frame=frame,
                                  trace=True)
        reference = executor.forward(codes, old_state=int_state, trace=True)
        row = {"index": index, "nodes": {}, "accumulators": {}}
        for name, value in reference["nodes"].items():
            row["nodes"][name] = compare_arrays(trace.nodes[name][0].numpy(), value)
        for name, value in reference["accumulators"].items():
            row["accumulators"][name] = compare_arrays(trace.accumulators[name][0].numpy(), value)
        row["heads"] = {name: compare_arrays(trace.heads[name][0].numpy(), value) for name, value in reference["heads"].items()}
        if qat.has_state:
            row["state"] = compare_arrays(trace.state.membrane[0].numpy(), reference["state"])
            row["cold_start"] = {"qat": bool(trace.state_stats.get("cold_start")), "executor": reference["stats"]["cold_start"]}
            if warm_chain:
                qat_state, int_state = trace.state.commit(), reference["state"]
        groups = [*row["nodes"].values(), *row["accumulators"].values(), *row["heads"].values(),
                  *([row["state"]] if "state" in row else [])]
        row["elements"] = sum(g["elements"] for g in groups)
        row["mismatches"] = sum(g["mismatches"] for g in groups)
        samples.append(row)
    return {"comparison": "QAT_FLOAT64_VS_INT8_BUNDLE_EXECUTOR(software.ml.integer_ops)", "graph_id": qat.graph_id,
            "samples": len(samples), "warm_chain": bool(qat.has_state and warm_chain),
            "elements_compared": sum(s["elements"] for s in samples),
            "total_mismatches": sum(s["mismatches"] for s in samples),
            "all_exact": all(s["mismatches"] == 0 for s in samples), "per_sample": samples}


FP32_VARIANTS = {"fp32_source_state": "FP32_SOURCE_STATE_VS_INT8_EXACT",
                 "fp32_master_weights": "FP32_MASTER_WEIGHTS_VS_INT8_EXACT"}


@torch.no_grad()
def fp32_vs_int8(fp32: nn.Module, qat: QATGraphModel, tensors: Sequence[Tensor], *, variant: str = "fp32_source_state",
                 identity: dict | None = None) -> dict[str, Any]:
    """Parity B: FP32 heads against the exact INT8 heads (real units) on the same inputs, every frame cold.

    ``variant`` says what ``fp32`` is (audit fix 07/11/2026, F16): ``fp32_source_state`` (the pre-fine-tune FP32 state the
    QAT model started from; the default, because ``load_fp32_source`` is what every caller passes) or
    ``fp32_master_weights`` (``MasterWeightsFP32``: the FP32 relaxation of the QAT model's own weights). The two differ by
    the fine-tune drift for a fine-tuned directory and are the same weights for a PTQ one. The label of the comparison and
    the ``fp32`` block of the result name it; ``identity`` (the state hash) is copied into that block."""
    from software.training.parity import _head_metrics, _proposals, _task_metrics
    if variant not in FP32_VARIANTS:
        raise ValueError(f"variant must be one of {tuple(FP32_VARIANTS)}")
    check_head_policy(qat.semantic_task_id, "per_channel" if isinstance(qat, PerChannelHeadQAT) else "per_tensor",
                      "fp32_vs_int8: ")
    parameters = qat.integer_parameters()
    head_layers = {node["output"]: node["name"] for node in qat.graph["layers"]}
    heads = [output["id"] for output in qat.graph["outputs"]]
    left: dict[str, list[np.ndarray]] = {h: [] for h in heads}
    right: dict[str, list[np.ndarray]] = {h: [] for h in heads}
    for index, x in enumerate(tensors):
        kwargs = {"state": None, "frame": cold_frame(index, "parityB")} if qat.has_state else {}
        a = fp32(x[None].float(), **kwargs).outputs
        b = qat.forward_codes(x[None].to(torch.float64), **kwargs)
        for head in heads:
            left[head].append(a[head].double().numpy())
            unit = np.asarray(b.units[head], dtype=np.float64).reshape(1, -1, 1, 1) if np.ndim(b.units[head]) else b.units[head]
            right[head].append(b.heads[head].numpy() * unit)
    lhs = {h: np.concatenate(v) for h, v in left.items()}
    rhs = {h: np.concatenate(v) for h, v in right.items()}
    return {"comparison": FP32_VARIANTS[variant], "fp32": {"variant": variant, **(identity or {})},
            "graph_id": qat.graph_id, "samples": len(tensors),
            "heads": {h: _head_metrics(lhs[h], rhs[h], float(np.max(parameters.scales[h])),
                                       parameters.layers[head_layers[h]]["weights"]) for h in heads},
            "head_policy": "per_channel" if isinstance(qat, PerChannelHeadQAT) else "per_tensor",
            "task": _task_metrics(qat.semantic_task_id, lhs, rhs), "proposed_thresholds": _proposals(qat.semantic_task_id)}


def _summary(task: str, report: dict) -> dict:
    """The headline numbers of one evaluate_public report (the targets of 01/11 and the coarse AP)."""
    if task == "perception_coarse":
        vehicle = report["objects"]["vehicle"]
        best_f1 = max((row["f1"] or 0.0) for row in vehicle["all"]["sweep"].values())
        return {"vehicle_ap": vehicle["all"]["ap"], "vehicle_best_f1": best_f1,
                "rider_ap": report["objects"]["rider"]["all"]["ap"], "head_ap": report["objects"]["head"]["all"]["ap"],
                "motorcycle_flag_accuracy": vehicle["motorcycle_flag_on_matched"]["accuracy"]}
    if task == "plate_roi128x192" and "argmax_corner_error_letterbox_px" in report:
        out = {k: report["argmax_corner_error_letterbox_px"][k] for k in ("median", "share_le_8px", "mean")}
        if report.get("end_to_end_ocr"):
            out.update(e2e_exact=report["end_to_end_ocr"]["exact_match_rate"], e2e_cer=report["end_to_end_ocr"]["character_error_rate"])
        return out
    metrics = report["metrics"]
    if task == "helmet_roi96":
        classes = metrics.get("per_class") or {}
        f1 = [classes.get(name, {}).get("f1") for name in ("helmet", "no_helmet")]
        return {"accuracy": metrics.get("accuracy"),
                "macro_f1_helmet_no_helmet": None if None in f1 else (f1[0] + f1[1]) / 2, "per_class": classes}
    if task == "ocr_line32x160":
        return {"exact_match": metrics.get("exact_match_rate"), "cer": metrics.get("character_error_rate")}
    return metrics


def evaluate_int8(qat_dir: str | Path, built: str | Path, split: str, *, limit: int | None = None,
                  cache_dir: str | Path | None = None, ocr_qat: str | Path | None = None,
                  plate_regression_cells: str = "centre", iou: float = 0.5, fp32: bool = True) -> dict:
    """INT8 task metrics (QAT in float64 = integer arithmetic) next to the FP32 metrics of the PRE-FINE-TUNE source state
    of the record, with the exact meters and decoders of ``evaluate_public`` (coarse: object AP; plate: arg-max corners and,
    with ``ocr_qat``, the end-to-end reading; helmet/OCR: the project meters).

    Audit fix 07/11/2026: the FP32 side is ``fp32_source_state`` (its hash is checked against the record, and for a
    fine-tuned directory ``fp32_control.same_weights_as_int8_model`` is False: the INT8 minus FP32 difference then holds the
    fine-tune drift as well as the quantisation error, F16); the common-unit rule applies (a per-channel helmet / OCR
    directory is refused, F19); the box encoding of a coarse record is required and must agree with the source run's
    summary (F3); every inner report is stamped with what actually ran through ``weights`` (F33); the output carries
    ``code_identity`` (F15).

    ``plate_regression_cells`` is accepted for the command lines of the as-run chain and has no effect: the plate is always
    measured end to end (``measure_plate_e2e``: arg-max corners, with ``ocr_qat`` also the reading), which reads no
    regression-cell policy (the branch that passed it to the cell meter was unreachable and is gone)."""
    from . import evaluate_public as ev
    qat_dir = Path(qat_dir)
    record = read_qat_record(qat_dir)
    task, state = record["task"], Path(record["source_state"])
    check_head_policy(task, record.get("head_policy", "per_tensor"), f"{qat_dir}: ")
    code = code_identity()
    qat, record = load_qat(qat_dir)
    encoding = record_box_encoding(record, str(qat_dir))
    int8 = Float64Model(qat)
    int8_weights = {"kind": "int8_qat_float64", "qat_dir": str(qat_dir), "qat_state_sha256": record["qat_state_sha256"],
                    "scales_sha256": record["scales_sha256"]}
    variants: dict[str, tuple[nn.Module, dict]] = {"int8": (int8, int8_weights)}
    provenance: dict[str, dict | None] = {"int8": None, "fp32": None}
    if encoding is not None:
        provenance["int8"] = resolve_encoding_checked(qat_dir / "qat_state.pt", encoding)[1]
    fp32_control = None
    if fp32:
        fp32_model, fp32_weights = load_fp32_source(record)
        variants["fp32"] = (fp32_model, fp32_weights)
        fp32_control = {"label": "fp32_source_state", "state_sha256": fp32_weights["state_sha256"],
                        "same_weights_as_int8_model": record.get("qat_finetune") is None}
        if encoding is not None:
            provenance["fp32"] = resolve_encoding_checked(state, encoding)[1]   # refused when the source run says otherwise
    ocr_record = ocr_int8 = ocr_fp32 = None
    if ocr_qat is not None:
        ocr, ocr_record = load_qat(ocr_qat)
        ocr_int8 = Float64Model(ocr), {"kind": "int8_qat_float64", "qat_dir": str(ocr_qat),
                                       "qat_state_sha256": ocr_record["qat_state_sha256"],
                                       "scales_sha256": ocr_record["scales_sha256"]}
        if fp32:
            ocr_fp32 = load_fp32_source(ocr_record)
    reports = {}
    for name, (model, weights) in variants.items():
        if task == "perception_coarse":
            reports[name] = ev.measure_coarse_objects(Path(built), state, split, limit=limit, cache_dir=cache_dir,
                                                      iou_min=iou, graph=record["graph_id"], model=model,
                                                      box_encoding=encoding, weights=weights,
                                                      box_encoding_provenance=provenance[name])
        elif task == "plate_roi128x192":
            ocr_model, ocr_state, plate_weights = None, None, weights
            if ocr_record is not None:
                ocr_state = Path(ocr_record["source_state"])
                ocr_model, ocr_weights = ocr_int8 if name == "int8" else (ocr_fp32[0], ocr_fp32[1])
                plate_weights = {**weights, "ocr": ocr_weights}
            reports[name] = ev.measure_plate_e2e(Path(built), state, ocr_state, split, limit=limit, plate_model=model,
                                                 ocr_model=ocr_model, weights=plate_weights)
        else:
            reports[name] = ev.measure(task, Path(built), state, split, limit=limit, cache_dir=cache_dir, model=model,
                                       graph=record["graph_id"], weights=weights)
    summary = {name: _summary(task, report) for name, report in reports.items()}
    return {"schema": "EITS_PUBLIC_INT8_EVALUATION_1", "task": task, "split": split, "qat": str(qat_dir),
            "qat_state_sha256": record["qat_state_sha256"], "source_state_sha256": record["source_state_sha256"],
            "graph_id": record["graph_id"], "box_encoding": record.get("box_encoding"),
            "box_encoding_source": None if provenance["int8"] is None else provenance["int8"]["source"],
            "head_policy": record.get("head_policy", "per_tensor"),
            "scales_source": scales_source_of(record), "fp32_control": fp32_control, "code_identity": code,
            "ocr_qat": None if ocr_qat is None else str(ocr_qat), "arithmetic": "QAT float64 = integer backend",
            "summary": summary, "reports": reports,
            "scope": "Public measurement of dev weights; INT8 = exact integer arithmetic of the calibrated QAT model"}


# ------------------------------------------------------------------------------------------------ QAT fine-tune
BOX_SIZE_ERROR_UNITS = {"linear": "px", "log": "abs_delta_ln_x_stride"}      # the labels evaluate_public writes (a test keeps them equal)


def label_box_units(metrics: dict, encoding: str | None) -> dict:
    """Copy of a frozen coarse metrics block with the unit of its box size errors named (``box_size_error_unit``): under
    the log box encoding ``box_w_mae_px`` / ``box_h_mae_px`` are |delta ln(side / stride)| x stride, not pixels (audit fix
    07/11/2026, F21; the same label ``evaluate_public`` writes). Every frozen value is kept; ``encoding`` None adds nothing."""
    labelled = copy.deepcopy(metrics)
    if encoding is None:
        return labelled
    unit = BOX_SIZE_ERROR_UNITS[encoding]
    labelled["box_size_error_unit"] = unit
    for entity in labelled["entities"].values():
        entity["box_size_error_unit"] = unit
    return labelled


def labelled_metrics(task: str, metrics: dict, box_encoding: str | None) -> dict:
    """The metrics block that ``qat_finetune`` records as its DEV best: the frozen ``evaluate`` metrics of a coarse model
    with the unit of their box errors named (``label_box_units``, audit fix 07/11/2026, F21) whichever encoding it uses
    ('px' under linear too), the frozen dict itself for any other task or when the encoding is not known (``None``)."""
    if task == "perception_coarse" and box_encoding is not None:
        return label_box_units(metrics, box_encoding)
    return metrics


def qat_finetune(qat: QATGraphModel, task: str, train_data: Any, dev_data: Any, out_dir: str | Path, *, steps: int,
                 lr: float, max_seconds: float, eval_every: int, loss: nn.Module | None = None, batch_size: int = 16,
                 weight_decay: float = 1e-4, seed: int = 1729, data_order_seed: int = 1741,
                 selection: tuple[str, str] | None = None, eval_batch_size: int = 8,
                 box_encoding: str | None = None) -> dict[str, Any]:
    """Bounded QAT fine-tune on the CPU (module docstring). Refuses to start unless the gate of
    configs/model_training.json is open and bound to the data pins of ``train_data``/``dev_data``.

    Guards (audit fix 07/11/2026, F18): the gate (PermissionError, before any data is touched and before the output
    directory exists), the data pins (PermissionError when ``_bind_to_approved_data`` does not report ``bound_to_data``),
    the step cap of the gate and ``max_seconds`` <= 1,800 s (ValueError), a non-finite loss or gradient norm (status
    ``stopped_non_finite``) and train / dev disjointness are kept. NOT kept, unlike the frozen ``Trainer``: the divergence
    stop, ``eval_every`` <= 16, the pilot batch size, the train-data audit, the post-step finite-parameter check, the skip of
    a step without supervision, the ``DevGraphModel`` scope check and resume; ``QAT_GUARDS_KEPT`` / ``QAT_GUARDS_NOT_KEPT``
    say so in full and the result records both next to the stop conditions. ``box_encoding`` (coarse only) labels the unit
    of the frozen meter's box errors in the recorded metrics (F21)."""
    from software.training.augment import build_policy
    from software.training.data import TrainingSource, build_sampler, check_real_pair, stable_seed
    from software.training.evaluate import PRIMARY_METRICS, evaluate, run_window
    from software.training.losses import build_loss
    from software.training.loop import PILOT_MAX_SECONDS, _bind_to_approved_data, pilot_gate
    gate = pilot_gate()
    if gate["training_authorized"] is not True:
        raise PermissionError("configs/model_training.json does not hold training_authorized: true (gate closed)")
    if not (0 < max_seconds <= PILOT_MAX_SECONDS) or steps < 1 or steps > gate["max_steps"]:
        raise ValueError("max_seconds must be in (0, 1800] and steps within the gate's step cap")
    if (min(eval_every, batch_size, eval_batch_size) < 1 or not (math.isfinite(lr) and lr > 0)
            or not (math.isfinite(weight_decay) and weight_decay >= 0)):
        raise ValueError("eval_every, batch_size and eval_batch_size must be >= 1, lr finite and positive, weight_decay "
                         "finite and non-negative")
    if box_encoding is not None and box_encoding not in BOX_ENCODINGS:
        raise ValueError(f"box_encoding must be one of {BOX_ENCODINGS}")
    train_source = TrainingSource(train_data, task=task, split="train", augment=build_policy(task))
    dev_source = TrainingSource(dev_data, task=task, split="dev")
    check_real_pair(train_source, dev_source)
    binding = _bind_to_approved_data(gate, train_source, dev_source)
    if not binding.get("bound_to_data"):
        raise PermissionError("the gate is not bound to the data pins of this run")
    torch.manual_seed(seed)
    out = Path(out_dir)
    out.mkdir(parents=True, exist_ok=False)
    qat.train()
    qat.update_scales = True
    loss_fn = loss if loss is not None else build_loss(task)
    optimizer = torch.optim.AdamW(qat.parameters(), lr=lr, weight_decay=weight_decay)
    batch = 1 if task == "perception_coarse" else batch_size
    sampler = build_sampler(train_source, batch_size=batch, seed=data_order_seed, sequence_frames=1)
    metric, mode = selection or PRIMARY_METRICS[task]
    history, best, started, step, epoch = [], None, time.monotonic(), 0, 0

    def dev_report() -> dict:
        report = evaluate(qat, dev_source, "dev", batch_size=eval_batch_size, sequence_frames=1)
        return report

    def better(value: float | None) -> bool:
        if value is None or not math.isfinite(value):
            return False
        return best is None or (value > best["value"] if mode == "max" else value < best["value"])

    report = dev_report()
    value = report["metrics"].get(metric)
    best = ({"step": 0, "value": value, "metrics": labelled_metrics(task, report["metrics"], box_encoding)}
            if value is not None else None)
    torch.save(qat.state_dict(), out / "qat_state_step0.pt")
    status = "completed"
    while step < steps:
        units = sampler.epoch(epoch)
        for position, unit in enumerate(units):
            if step >= steps:
                break
            if time.monotonic() - started >= max_seconds:
                status = "stopped_time_cap"
                break
            aug_seed = stable_seed("aug", data_order_seed, epoch, position)
            batches = train_source.unit(unit, aug_seed=aug_seed)
            outputs = run_window(qat, task, batches, bptt=False)
            total = sum(loss_fn(o, b.supervision).total for o, b in zip(outputs, batches)) / len(batches)
            if not torch.isfinite(total):
                status = "stopped_non_finite"
                break
            optimizer.zero_grad(set_to_none=True)
            total.backward()
            norm = torch.nn.utils.clip_grad_norm_(qat.parameters(), 1.0)
            if not torch.isfinite(norm):
                status = "stopped_non_finite"
                break
            optimizer.step()
            step += 1
            history.append({"step": step, "loss": float(total.detach()), "grad_norm": float(norm)})
            if step % eval_every == 0 or step == steps:
                qat.eval()
                report = dev_report()
                qat.train()
                value = report["metrics"].get(metric)
                if better(value):
                    best = {"step": step, "value": value, "metrics": labelled_metrics(task, report["metrics"], box_encoding)}
                    torch.save(qat.state_dict(), out / "qat_state_best.pt")
        if status != "completed":
            break
        epoch += 1
    qat.update_scales = False
    qat.eval()
    torch.save(qat.state_dict(), out / "qat_state_last.pt")
    with open(out / "train_log.jsonl", "w") as handle:
        for row in history:
            handle.write(json.dumps(row) + "\n")
    return {"status": status, "steps": step, "elapsed_seconds": time.monotonic() - started, "best": best,
            "selection": [metric, mode], "lr": lr, "batch_size": batch, "data_order_seed": data_order_seed,
            "gate_config_sha256": gate["config_sha256"], "binding": binding, "owner_request": OWNER_REQUEST,
            "decision": QAT_DECISION,
            "stop_conditions": {"max_seconds": max_seconds, "pilot_max_seconds": PILOT_MAX_SECONDS, "max_steps": steps,
                                "gate_max_steps": gate["max_steps"], "eval_every": eval_every, "divergence": None,
                                "non_finite": "loss and clipped gradient norm before the optimiser step"},
            "guards_kept": list(QAT_GUARDS_KEPT), "guards_not_kept": list(QAT_GUARDS_NOT_KEPT),
            "box_encoding": box_encoding if task == "perception_coarse" else None,
            "metric_notes": [LOG_BOX_UNIT_NOTE] if task == "perception_coarse" and box_encoding == "log" else []}


PREPROCESSING = {
    "perception_coarse": {"input": "RGB8 -> 640x384 letterbox, half-pixel bilinear with one final round-half-even, "
                                   "centred padding U8 128; S8 = U8 - 128, CHW 3x384x640 (software/public_data/render.py, "
                                   "byte-equal to scripts/coarse_pixel_reference.py)", "input_scale": 1.0 / 128},
    "plate_roi128x192": {"input": "vehicle ROI -> 192x128 fit, nearest at pixel centres, padding U8 128; S8 = U8 - 128, "
                                  "CHW 3x128x192 (software/public_data/encoders.py encode_plate)", "input_scale": 1.0 / 128},
    "ocr_line32x160": {"input": "rectified one-line plate -> software.ml.preprocess ocr_line32x160 (gray (77R+150G+29B+128)"
                                ">>8, 160x32 fit, padding 128); S8 = U8 - 128, CHW 1x32x160", "input_scale": 1.0 / 128},
    "helmet_roi96": {"input": "head crop -> software.ml.scnn_dataset._crop_p0 helmet_roi96 (96x96 fit, nearest, padding "
                              "128); S8 = U8 - 128, CHW 3x96x96", "input_scale": 1.0 / 128},
}


def decode_metadata(task: str, qat: QATGraphModel, box_encoding: str | None) -> dict[str, Any]:
    """How the CPU turns the raw heads of this model into results (no thresholds are chosen here)."""
    from software.ml.losses import OCR_ALPHABET, OCR_BLANK
    from software.training.losses import CHANNEL_SEMANTICS, HEAD_STRIDE_PX
    from .coarse_box_b import LOG_SIZE_MAX, LOG_SIZE_MIN, SIZE_CHANNELS
    scales = qat.integer_parameters().scales
    heads = {}
    for output in qat.graph["outputs"]:
        name = output["id"]
        channels = next(node["output_shape_chw"] for node in qat.graph["layers"] if node["output"] == name)
        entry = {"shape_chw": channels, "dtype": "<i4 raw accumulator, CHW, zero point 0",
                 "real_value_of_one_step_per_channel": head_units(scales[name], channels[0])}
        if name in CHANNEL_SEMANTICS:
            entry["stride_px"] = HEAD_STRIDE_PX[name]
            entry["channels"] = [{"index": c.index, "name": c.name, "kind": c.kind, "meaning": c.meaning}
                                 for c in CHANNEL_SEMANTICS[name]]
            if box_encoding == "log" and name in SIZE_CHANNELS:
                for c in entry["channels"]:
                    if c["index"] in SIZE_CHANNELS[name]:
                        c["meaning"] = "ln(side / stride) [Direction B log encoding]; side = stride * exp(clamp(v, %g, %g))" % (
                            LOG_SIZE_MIN, LOG_SIZE_MAX)
        heads[name] = entry
    rule = {"perception_coarse": "objectness logit = acc * unit; sigmoid >= caller threshold; 3x3 peak; NMS IoU 0.5 per "
                                 "category; centre = (col + dx) * stride, (row + dy) * stride; size per box_encoding",
            "plate_roi128x192": "arg-max objectness cell; corner k = (8 col + 4 + 8 dx_k, 8 row + 4 + 8 dy_k) in the "
                                "192x128 letterbox, order TL TR BR BL",
            "ocr_line32x160": f"greedy CTC on the raw S32 (common unit): winner = argmax, ties to the lowest index, blank "
                              f"{OCR_BLANK} emits nothing but updates previous; alphabet {OCR_ALPHABET}",
            "helmet_roi96": "argmax of the raw S32 logits (common unit), ties to the lowest index: 0 helmet, 1 no_helmet, "
                            "2 unverifiable"}[task]
    return {"heads": heads, "rule": rule, "box_encoding": box_encoding,
            "argmax_on_raw_requires_common_unit": task in ("ocr_line32x160", "helmet_roi96")}


def scales_source_of(record: dict) -> str:
    """How the activation scales of a QAT directory came about: 'observer EMA at the selected fine-tune step' whenever the
    record has a ``qat_finetune`` block (whatever an older record says: the 64 calibration rows do not derive the scales
    of a fine-tuned state), else the record's ``scales_source``, else 'PTQ calibration'."""
    if record.get("qat_finetune"):
        return SCALES_SOURCE_FINETUNE
    return record.get("scales_source") or SCALES_SOURCE_PTQ


def bundle_meta(qat: QATGraphModel, record: dict) -> dict[str, Any]:
    """``meta.json`` content of one bundle model, from its QAT record: the fields that define the model and nothing that
    depends on the run (audit fix 07/11/2026, F20 / F59). Graph and head policy, scales, decode block, source and QAT state
    hashes, the calibration RULE (split, row counts, dataset pins, batch; not the path of the built directory and not the
    stopwatch), ``scales_source`` and, for a fine-tuned directory, which fine-tune step was selected. A fine-tuned
    directory's calibration is labelled as the calibration of the START state: its scales are the observer EMA at the
    selected step. The writer (``int8_bundle.build_bundle``) refuses host paths and wall-clock keys in this mapping."""
    task = record["task"]
    finetune, calibration = record.get("qat_finetune"), record.get("calibration")
    best = (finetune or {}).get("best") or {}
    provenance = {"source_state_sha256": record["source_state_sha256"], "qat_state_sha256": record["qat_state_sha256"],
                  "observer_momentum": record.get("observer_momentum"), "scales_source": scales_source_of(record),
                  "calibration": None if not calibration else {
                      **{key: calibration[key] for key in CALIBRATION_META_FIELDS if key in calibration},
                      "role": "start_state_of_the_fine_tune" if finetune else "scales"},
                  "qat_finetune": None if not finetune else {
                      "selected_state": finetune.get("best_state"), "selected_step": best.get("step"),
                      "steps_run": finetune.get("steps"), "status": finetune.get("status")}}
    return {"task": task, "head_policy": record.get("head_policy", "per_tensor"),
            "scales": jsonable_scales(qat.integer_parameters().scales), "preprocessing": PREPROCESSING[task],
            "decode": decode_metadata(task, qat, record_box_encoding(record)), "provenance": provenance,
            "numeric_contract": NUMERIC_CONTRACT}


def bundle_entry(key: str, qat_dir: str | Path, *, allow_bias_clamp: bool = False
                 ) -> tuple[str, dict, dict, dict, QATGraphModel, dict]:
    """(key, graph, layers, meta, qat, record) of one bundle model from its QAT directory (``bundle_meta`` is the meta).

    Refuses, before anything is written (audit fix 07/11/2026): a per-channel helmet / OCR record (common-unit rule, F19),
    a coarse record without a box encoding or whose encoding contradicts the summary next to its source state (F3), and a
    model with an S32 bias clamp or bias-bound violation (``bias_clamp_report``, F17) unless ``allow_bias_clamp``."""
    record = read_qat_record(qat_dir)
    check_head_policy(record["task"], record.get("head_policy", "per_tensor"), f"{key}: ")
    qat, record = load_qat(qat_dir)
    encoding = record_box_encoding(record, f"{key}: {qat_dir}")
    if encoding is not None:
        resolve_encoding_checked(record["source_state"], encoding)    # refused when the source run's summary says otherwise
    clamps = bias_clamp_report(qat)
    if clamps["total_bound_exceeded"] and not allow_bias_clamp:
        raise PolicyRefusal(f"{key}: {clamps['total_clamped']} S32 bias code(s) are clamped by the quantiser and "
                            f"{clamps['total_bound_exceeded']} channel(s) can leave S32 (bias + worst-case accumulator): the exported "
                            "bias is not the trained one; pass --allow-bias-clamp to bundle it anyway (recorded)")
    return key, qat.graph, export_integer_layers(qat), bundle_meta(qat, record), qat, record


def bundle_provenance(qat_dir: str | Path, qat: QATGraphModel, record: dict, *, allow_bias_clamp: bool = False) -> dict:
    """Manifest provenance of one model: everything the bundle meta leaves out (paths, the full calibration and fine-tune
    records, the code identity of the run that wrote the QAT directory, the box-encoding check, the bias-clamp counts)."""
    box = box_encoding_check(record) if record["task"] == "perception_coarse" else None
    return finite_json({
        "qat_dir": str(qat_dir), "qat_state_sha256": record["qat_state_sha256"], "task": record["task"],
        "source_state": record["source_state"], "source_state_sha256": record["source_state_sha256"],
        "head_policy": record.get("head_policy", "per_tensor"), "scales_source": scales_source_of(record),
        "box_encoding": box, "calibration": record.get("calibration"), "qat_finetune": record.get("qat_finetune"),
        "record_code_identity": record.get("code_identity"),
        "bias_clamps": {**compact_bias_clamps(bias_clamp_report(qat)), "allowed": bool(allow_bias_clamp)}})


def golden_vectors(directory: Path, parsed: dict, rows: dict[str, list[Tensor]], *, inputs: dict | None = None,
                   policy: dict | None = None) -> dict:
    """Golden inputs and outputs from the READ-BACK bundle (executor on its tensors), each frame a cold start.
    ``inputs`` (model key -> ``read_rows`` identity: built directory, role, rule, row counts, dataset pins) and ``policy``
    are written into ``golden_index.json`` (audit fix 07/11/2026, F22 / F54: it used to say nothing about where the input
    images came from)."""
    index = {"schema": "EITS_SCNN_INT8_GOLDEN_1", "models": {}, **({"policy": policy} if policy else {})}
    for key, tensors in rows.items():
        executor = IntegerExecutor(parsed[key]["graph"], parsed[key]["layers"])
        cases = []
        for number, x in enumerate(tensors):
            codes = input_codes(x)
            result = executor.forward(codes)
            files = {"input": (f"{key}_{number:02d}.input.s8", codes.tobytes(order="C"))}
            for head, value in result["heads"].items():
                files[head] = (f"{key}_{number:02d}.{head}.s32", np.ascontiguousarray(value.astype("<i4")).tobytes(order="C"))
            if result["state"] is not None:
                files["p4_state"] = (f"{key}_{number:02d}.p4_state.s16",
                                     np.ascontiguousarray(result["state"].astype("<i2")).tobytes(order="C"))
            entry = {}
            for role, (name, raw) in files.items():
                with open(directory / name, "xb") as handle:
                    handle.write(raw)
                entry[role] = {"file": name, "bytes": len(raw), "sha256": hashlib.sha256(raw).hexdigest()}
            cases.append(entry)
        index["models"][key] = {"cases": cases, "cold_start": True, "input_shape_chw": parsed[key]["graph"]["input"]["shape_chw"],
                                **({"inputs": inputs[key]} if inputs and key in inputs else {})}
    (directory / "golden_index.json").write_text(json.dumps(index, indent=1, sort_keys=True) + "\n")
    return index


GOLDEN_SUFFIXES = (".s8", ".s16", ".s32")


def check_golden(directory: Path, golden: dict, key: str, parsed_model: dict, executor: IntegerExecutor) -> dict[str, Any]:
    """The golden vectors of one model against the READ-BACK bundle (audit fix 07/11/2026, F14): every file named in
    ``golden_index.json`` (input, every head and, for a stateful graph, the P4 state) must exist with the SHA-256 and size
    the index gives, the input must run through the executor (cold start) to exactly the head and state bytes of the files,
    and the case must hold exactly the files the graph produces. ``problems`` lists what failed (empty: reproduced)."""
    index = (golden.get("models") or {}).get(key)
    if not isinstance(index, dict):
        return {"cases": 0, "files_checked": 0, "all_reproduced": False, "problems": ["MODEL_NOT_IN_GOLDEN_INDEX"],
                "inputs": None}
    problems: list[str] = []
    cases = index.get("cases") or []
    shape = tuple(parsed_model["graph"]["input"]["shape_chw"])
    if not cases:
        problems.append("NO_CASES")
    if index.get("cold_start") is not True:
        problems.append("COLD_START_FLAG")
    if tuple(index.get("input_shape_chw") or ()) != shape:
        problems.append("INPUT_SHAPE")
    checked = [0]

    def read(number: int, role: str, entry: Any) -> bytes | None:
        name = entry.get("file") if isinstance(entry, dict) else None
        if not isinstance(name, str) or Path(name).name != name or not (directory / name).is_file():
            problems.append(f"case{number}.{role}_FILE")
            return None
        raw = (directory / name).read_bytes()
        checked[0] += 1
        if hashlib.sha256(raw).hexdigest() != entry.get("sha256") or len(raw) != entry.get("bytes"):
            problems.append(f"case{number}.{role}_SHA256")
        return raw

    for number, case in enumerate(cases):
        raw = read(number, "input", case.get("input"))
        if raw is None or len(raw) != int(np.prod(shape)):
            problems.append(f"case{number}.input_BYTES")
            continue
        result = executor.forward(np.frombuffer(raw, dtype=np.int8).reshape(shape).copy())
        roles = {"input", *result["heads"], *(["p4_state"] if result["state"] is not None else [])}
        if set(case) != roles:
            problems.append(f"case{number}_ROLES")
        for head, value in result["heads"].items():
            got = read(number, head, case.get(head))
            if got is not None and got != np.ascontiguousarray(value.astype("<i4")).tobytes():
                problems.append(f"case{number}.{head}_BYTES")
        if result["state"] is not None:
            got = read(number, "p4_state", case.get("p4_state"))
            if got is not None and got != np.ascontiguousarray(result["state"].astype("<i2")).tobytes():
                problems.append(f"case{number}.p4_state_BYTES")
    return {"cases": len(cases), "files_checked": checked[0], "all_reproduced": not problems, "problems": problems,
            "inputs": index.get("inputs")}


def meta_differences(got: dict, expected: dict) -> list[str]:
    """Names of the content fields of a parsed ``meta.json`` (``got``) that differ from ``bundle_meta`` of the QAT source
    (``expected``): task, head policy, scales, preprocessing, decode block (head units, box encoding, channel meaning),
    numeric contract and provenance (audit fix 07/11/2026, F14: ``verify`` compared tensors only, so a meta built from the
    wrong state or the wrong encoding passed). A bundle written before the audit fix (no ``scales_source``) is compared on
    the fields whose format did not change: the provenance on the two state hashes."""
    got = {key: value for key, value in got.items() if key not in RESERVED_META_KEYS}
    want = json.loads(json_bytes(expected))
    provenance = got.get("provenance") or {}
    differences = [name for name in ("task", "head_policy", "scales", "preprocessing", "decode", "numeric_contract")
                   if json_bytes(got.get(name)) != json_bytes(want[name])]
    if "scales_source" not in provenance:
        differences += [f"provenance.{name}" for name in ("source_state_sha256", "qat_state_sha256")
                        if provenance.get(name) != want["provenance"][name]]
    else:
        if json_bytes(got.get("provenance")) != json_bytes(want["provenance"]):
            differences.append("provenance")
        if set(got) != set(want):
            differences.append("meta_keys")
    return differences


def verification_rows(has_state: bool, rows: int, chain: int) -> int:
    """Rows ``verify`` reads for one model: the ``rows`` cold rows, and for a stateful graph at least the ``chain`` frames of
    its warm P4 chain (a chain longer than ``rows`` would otherwise stop short of its length and fail the flag check)."""
    return max(rows, chain) if has_state else rows


def chain_flags_ok(flags: Sequence[dict], chain: int) -> bool:
    """The cold flags of a warm P4 chain of ``chain`` frames must read [cold, warm, warm, ...] on both sides (QAT and
    executor): frame 0 a cold start, every later frame warm with the state the previous one committed (audit fix
    07/11/2026, F14: the flags were recorded but never asserted)."""
    return len(flags) == chain and list(flags) == [{"qat": index == 0, "executor": index == 0} for index in range(chain)]


def is_official_refusal(error: BaseException) -> bool:
    """True only for the identity refusal of the release numeric package: a plain ``ValueError`` (not a subclass such as
    ``BundleError``) whose message is one of ``OFFICIAL_ADMISSION_REFUSALS`` (audit fix 07/11/2026, F23)."""
    return type(error) is ValueError and str(error) in OFFICIAL_ADMISSION_REFUSALS


def official_comparison(graph: dict, layers: dict, executor: IntegerExecutor, tensors: Sequence[Tensor], key: str, *,
                        rows: int, chain: int) -> dict[str, Any]:
    """The official integer backend (``IntegerGraphModel`` of the release package, the four v1 graphs only) on the BUNDLE
    tensors against the executor: node outputs, conv accumulators, heads and, for the stateful graph, the P4 state of a
    warm chain with the frame context and commit that the backend demands. The result has a distinct ``state``:
    ``compared`` (with the mismatch count), ``skipped`` (only when the release package refuses this tree: its own message
    is recorded) or ``not_applicable`` (another graph). Any other error propagates (audit fix 07/11/2026, F23)."""
    graph_id = graph["id"]
    if graph_id not in OFFICIAL_BACKEND_GRAPHS:
        return {"state": "not_applicable", "reason": "the release numeric package admits the four v1 graphs only"}
    from software.ml.model import IntegerGraphModel, make_synthetic_parameter_binding
    from software.ml.numeric_package import load_numeric_packages
    try:
        package = load_numeric_packages()[graph_id]
        binding = make_synthetic_parameter_binding(graph, package, layers, fixture_id="B11_BUNDLE_" + key)
        official = IntegerGraphModel(graph, package, binding)
    except ValueError as error:
        if not is_official_refusal(error):
            raise
        return {"state": "skipped", "refusal": str(error), "scope": "the release numeric package refused this tree; "
                                                                    "the official comparison did not run"}
    stateful = executor.has_state
    frames = list(tensors[:chain] if stateful else tensors[:rows])
    mismatches = elements = 0
    state = None

    def count(ours: np.ndarray, theirs: np.ndarray) -> None:
        nonlocal mismatches, elements
        comparison = compare_arrays(ours, theirs)
        mismatches, elements = mismatches + comparison["mismatches"], elements + comparison["elements"]

    for index, x in enumerate(frames):
        codes = input_codes(x)
        ours = executor.forward(codes, old_state=state, trace=True)
        if stateful:
            theirs = official.forward(codes, frame=FrameContext(epoch="b11_official", frame_id=index,
                                                                pts_ns=(index + 1) * 33_333_333), trace=True)
        else:
            theirs = official.forward(codes, trace=True)
        for name, value in theirs.intermediates.items():
            count(ours["nodes"][name], value)
        for name, value in theirs.raw_accumulators.items():
            count(ours["accumulators"][name], value)
        for name, value in theirs.outputs.items():
            count(ours["heads"][name], value)
        if stateful:
            count(ours["state"], theirs.pending_state)
            official.commit(theirs, downstream_committed=True)
            state = ours["state"]
    return {"state": "compared", "rows": len(frames), "warm_chain": stateful, "elements_compared": elements,
            "mismatches": mismatches, "scope": binding["scope"]}


def chain_saturation(graph: dict, layers: dict, tensors: Sequence[Tensor]) -> dict[str, Any]:
    """Clamp-hit counts per node of the executor on a warm frame chain (audit item C3; frame 0 cold, later frames warm).

    An arithmetic statistic of the INT8 integer path, NOT a quality measure: it says how often the S8 clamp of a requantised
    conv (exact, from the unclipped RNE of the accumulator; for a ReLU conv ``clamped_low`` is the by-design clip of
    negatives), the clamp of an ADD, and the S16 clamp of the LIF membrane are hit, and how close a raw S32 head gets to the
    S32 range. The INT8 scales and every INT8 metric of this module come from cold still frames; this is the only place
    that looks at the hot P4 regime, and it measures nothing about AP or tracking."""
    from software.ml import integer_ops as ops
    from software.ml.integer_ops import S8_MAX, S8_MIN, S32_MAX
    executor = IntegerExecutor(graph, layers)
    nodes: dict[str, dict[str, Any]] = {}
    state, frames = None, {"cold": 0, "warm": 0}
    for x in tensors:
        regime = "cold" if state is None else "warm"
        frames[regime] += 1
        codes = input_codes(x)
        result = executor.forward(codes, old_state=state, trace=True)
        values = {graph["input"]["id"]: codes, **result["nodes"]}
        for node in graph["layers"]:
            op, name, params = node["op"], node["name"], executor.layers.get(node["name"], {})
            if op in CONV_OPS and node["requant"]:
                accumulator = result["accumulators"][node["output"]]
                try:
                    wide = ops.wide_requant_s32(accumulator, params["multipliers"], params["shifts"])
                    hits = {"clamped_high": int((wide > S8_MAX).sum()),
                            "clamped_low": int((wide < (0 if node["activation"] == "relu" else S8_MIN)).sum())}
                except OverflowError:
                    hits = {"unavailable": 1}
                counts = {"elements": int(accumulator.size), **hits}
            elif op == "add_requant_align":
                _, saturated = ops.add_aligned_s8(values[node["inputs"][0]], values[node["inputs"][1]],
                                                  left_multiplier=params["left_multipliers"], left_shift=params["left_shifts"],
                                                  right_multiplier=params["right_multipliers"], right_shift=params["right_shifts"])
                counts = {"elements": int(saturated.size), "clamped": int(saturated.sum())}
            elif op == "recurrent_lif":
                counts = {"elements": int(result["nodes"][node["output"]].size),
                          "state_saturated_cells": int(result["stats"]["state_saturated_cells"]),
                          "spikes": int(result["stats"]["spike_count"])}
            elif op in CONV_OPS:                                              # raw S32 head
                accumulator = result["accumulators"][node["output"]]
                counts = {"elements": int(accumulator.size),
                          "max_abs_accumulator": int(np.abs(accumulator.astype(np.int64)).max()),
                          "s32_max": S32_MAX}
            else:
                continue
            slot = nodes.setdefault(name, {"op": op, "cold": {}, "warm": {}})[regime]
            for field, value in counts.items():
                slot[field] = max(slot.get(field, 0), value) if field.startswith("max_") or field == "s32_max" \
                    else slot.get(field, 0) + value
        state = result["state"]
    return {"scope": "arithmetic statistic of the INT8 integer path on this frame chain (frame 0 cold, later frames warm); "
                     "not a quality measure: nothing here says anything about AP, recall or tracking",
            "frames": frames, "nodes": nodes}


def reference_spot_checks(graph: dict, layers: dict, executor: IntegerExecutor, oracles: dict, tensors: Sequence[Tensor], *,
                          rows: int, samples: int) -> dict[str, Any]:
    """Element spot checks against the Python reference models of the RTL arithmetic (``oracle_check``; not an RTL
    simulation) on the first rows, each a cold frame, and, for a stateful graph, on one WARM frame (frame 1 with the state
    of frame 0), so that the leak path of the LIF reference model is compared too. Reports the points that went through a
    reference model (``oracle_points``) apart from the copy-rule points (audit fix 07/11/2026, F25)."""
    from .oracle_check import spot_check
    frames = []
    for number, x in enumerate(tensors[:max(1, min(rows, 2))]):
        codes = input_codes(x)
        frames.append(spot_check(graph, layers, codes, executor.forward(codes, trace=True), oracles, samples=samples, seed=number))
    if executor.has_state and len(tensors) >= 2:
        previous = executor.forward(input_codes(tensors[0]))["state"]
        codes = input_codes(tensors[1])
        frames.append(spot_check(graph, layers, codes, executor.forward(codes, old_state=previous, trace=True), oracles,
                                 samples=samples, seed=len(frames), old_state=previous))
    first = frames[0]
    return {"scope": first["scope"], "sampling": first["sampling"],
            "frames": [{"cold_start": f["cold_start"], "checked": f["checked"], "oracle_points": f["oracle_points"],
                        "copy_rule_points": f["copy_rule_points"], "mismatches": f["mismatches"]} for f in frames],
            "checked": sum(f["checked"] for f in frames), "oracle_points": sum(f["oracle_points"] for f in frames),
            "copy_rule_points": sum(f["copy_rule_points"] for f in frames),
            "mismatches": sum(f["mismatches"] for f in frames),
            "per_node_methods": {n: v["method"] for n, v in first["nodes"].items()},
            "per_node_kinds": {n: v["kind"] for n, v in first["nodes"].items()},
            "oracle_scripts_sha256": first["oracle_scripts"]}


def _model_summary(entry: dict) -> dict[str, Any]:
    spot = entry["reference_model_spot_checks"]
    summary = {"bundle_equals_qat_export": entry["bundle_equals_qat_export"], "meta_matches_qat": entry["meta_matches_qat"],
               "cold_elements": entry["qat_vs_bundle_cold"]["elements_compared"],
               "cold_mismatches": entry["qat_vs_bundle_cold"]["total_mismatches"],
               "golden_cases": entry["golden"]["cases"], "golden_reproduced": entry["golden"]["all_reproduced"],
               "reference_points_checked": spot["checked"], "reference_oracle_points": spot["oracle_points"],
               "reference_copy_rule_points": spot["copy_rule_points"], "reference_mismatches": spot["mismatches"],
               "bias_bound_exceeded": entry["bias_clamps"]["total_bound_exceeded"],
               "box_encoding_contradicts_source_run": entry["box_encoding_check"]["contradicts_source_run"],
               "official_backend": entry["official_integer_backend"]}
    if "qat_vs_bundle_warm_chain" in entry:
        summary.update(warm_elements=entry["qat_vs_bundle_warm_chain"]["elements_compared"],
                       warm_mismatches=entry["qat_vs_bundle_warm_chain"]["total_mismatches"],
                       warm_chain_flags_ok=entry["warm_chain_flags_ok"])
    return summary


def verify_verdict(report: dict) -> dict[str, Any]:
    """Pass / fail of a verify report: every failed check is listed. A skipped official comparison fails unless
    ``allow_official_skip`` was given; an incomplete (``--partial``) verification is allowed and stays marked
    ``complete: False`` (audit fix 07/11/2026, F14 / F23 / F31)."""
    failures: list[str] = []
    if not report["models"]:
        failures.append("no model was verified")
    if report["golden_unreferenced_files"]:
        failures.append("golden files that golden_index.json does not name: " + ", ".join(report["golden_unreferenced_files"]))
    for key, entry in report["models"].items():
        def fail(text: str) -> None:
            failures.append(f"{key}: {text}")
        if not entry["bundle_equals_qat_export"]:
            fail("the bundle tensors differ from the QAT export")
        if entry["meta_differences"]:
            fail("meta.json differs from the QAT source in " + ", ".join(entry["meta_differences"]))
        if not entry["manifest_provenance_matches"]:
            fail("manifest.json provenance does not name this QAT state")
        if entry["box_encoding_check"]["contradicts_source_run"]:
            fail("the box encoding of the QAT record contradicts the summary of the run that trained its source state: "
                 + entry["box_encoding_check"]["refusal"])
        clamps = entry["bias_clamps"]
        if clamps["total_bound_exceeded"] and not clamps["allowed_by_manifest"]:
            fail(f"{clamps['total_clamped']} clamped S32 bias code(s) / {clamps['total_bound_exceeded']} bound violation(s) "
                 "in a bundle whose manifest does not record --allow-bias-clamp")
        if entry["qat_vs_bundle_cold"]["total_mismatches"] or not entry["qat_vs_bundle_cold"]["samples"]:
            fail("QAT float64 and the executor differ on the cold rows (or no row was compared)")
        if "qat_vs_bundle_warm_chain" in entry:
            if entry["qat_vs_bundle_warm_chain"]["total_mismatches"]:
                fail("QAT float64 and the executor differ on the warm P4 chain")
            if not entry["warm_chain_flags_ok"]:
                fail("the cold / warm flags of the P4 chain are not [cold, warm, warm, ...] of the requested length")
        if not entry["golden"]["all_reproduced"]:
            fail("golden vectors not reproduced: " + ", ".join(entry["golden"]["problems"][:6]))
        if entry["reference_model_spot_checks"]["mismatches"]:
            fail("the scalar reference models disagree with the executor")
        official = entry["official_integer_backend"]
        if official["state"] == "compared" and official["mismatches"]:
            fail(f"the official integer backend differs from the executor in {official['mismatches']} element(s)")
        if official["state"] == "skipped" and not report["allow_official_skip"]:
            fail(f"the official integer backend comparison was skipped ({official['refusal']}); run it with the release "
                 "numeric package admitted (gate closed, pinned sources unchanged) or pass --allow-official-skip")
    return {"ok": not failures, "failures": failures, "complete": report["complete"],
            "allow_official_skip": report["allow_official_skip"]}


def verify_bundle(bundle_dir: str | Path, sources: dict[str, str], built: str | Path, split: str, *, rows: int = 8,
                  chain: int = 4, oracle_samples: int = 24, cache_dir: str | Path | None = None, partial: bool = False,
                  allow_test_split: bool = False, allow_official_skip: bool = False) -> dict[str, Any]:
    """B11 evidence on written bytes: (1) reread with every hash and range check; (2) the bundle tensors equal the
    QAT export of each source and ``meta.json`` equals the meta of that source; (3) QAT float64 (trace) == executor on the
    BUNDLE tensors, every node/accumulator/head, each frame cold, and for a stateful graph also a warm P4 chain whose
    cold / warm flags are asserted, with the clamp-hit counts of its nodes; (4) the golden vectors reproduce and every golden
    file has the SHA-256 of ``golden_index.json``; (5) for v1 graphs, ``IntegerGraphModel`` (official backend, release
    package) on the bundle tensors == executor (a distinct ``compared`` / ``skipped`` / ``not_applicable`` state);
    (6) element spot checks against the Python reference models of the RTL arithmetic (cold rows and one warm frame).

    Audit fix 07/11/2026: every model of the bundle needs its source (``PolicyRefusal`` otherwise; ``partial`` allows a
    subset and the report says ``complete: False`` with ``unverified_models``); ``split`` ``public_test`` needs
    ``allow_test_split``; the report records the split, row identity and the code identity, and carries a ``verdict``
    (``ok`` / ``failures``) that the command line turns into its exit status."""
    from .int8_bundle import read_bundle
    from .oracle_check import load_rtl_oracles
    bundle_dir = Path(bundle_dir)
    code = code_identity()
    check_split_policy(split, allow_test_split, "verify")
    if rows < 1:
        raise PolicyRefusal("rows must be >= 1")
    if oracle_samples < 1:
        raise PolicyRefusal("oracle_samples must be >= 1")
    parsed = read_bundle(bundle_dir)
    unknown = sorted(set(sources) - set(parsed))
    unverified = [key for key in parsed if key not in sources]
    if unknown:
        raise PolicyRefusal(f"--model names models that are not in the bundle: {unknown} (the bundle holds {list(parsed)})")
    if unverified and not partial:
        raise PolicyRefusal(f"the bundle holds models with no --model source: {unverified}; a verification that skips them "
                            "does not verify the bundle (name every model, or pass --partial: the report then says complete: false)")
    # every source is loaded and matched with its bundle model before any verification work (a wrong --model, or a
    # stateful graph with chain < 2, is refused up front instead of failing late with an unrelated error)
    loaded: dict[str, tuple[Any, dict]] = {}
    for key in parsed:
        if key not in sources:
            continue
        qat, record = load_qat(sources[key])
        bundle_graph = parsed[key]["graph"]
        if bundle_graph.get("id") != qat.graph_id or graph_sha256(bundle_graph) != qat.graph_sha256:
            raise PolicyRefusal(f"--model {key}={sources[key]} holds graph {qat.graph_id} ({qat.graph_sha256[:12]}) but the "
                                f"bundle model {key!r} has graph {bundle_graph.get('id')} ({graph_sha256(bundle_graph)[:12]}): "
                                "wrong source for this model")
        if qat.has_state and chain < 2:
            raise PolicyRefusal("chain must be >= 2: a warm P4 chain needs a cold frame and at least one warm frame")
        loaded[key] = (qat, record)
    oracles = load_rtl_oracles()
    golden = json.loads((bundle_dir / "golden_index.json").read_text())
    manifest = json.loads((bundle_dir / "manifest.json").read_text())
    named = {name for model in (golden.get("models") or {}).values() for case in model.get("cases", [])
             for entry in case.values() if isinstance(entry, dict) for name in [entry.get("file")]}
    unreferenced = sorted(p.name for p in bundle_dir.iterdir() if p.is_file() and p.name.endswith(GOLDEN_SUFFIXES)
                          and p.name not in named)
    report: dict[str, Any] = {
        "bundle": str(bundle_dir), "bundle_bin_sha256": sha256_file(bundle_dir / "bundle.bin"), "built": str(built),
        "split": split, "test_split_allowed": bool(allow_test_split), "rows_requested": rows, "chain_requested": chain,
        "oracle_samples": oracle_samples, "bundle_models": list(parsed), "unverified_models": unverified,
        "complete": not unverified, "partial": bool(partial), "allow_official_skip": bool(allow_official_skip),
        "golden_unreferenced_files": unreferenced, "code_identity": code, "models": {}}
    for key in parsed:
        if key not in sources:
            continue
        qat_dir = sources[key]
        qat, record = loaded[key]
        entry: dict[str, Any] = {"qat_dir": str(qat_dir), "task": record["task"],
                                 "qat_state_sha256": record["qat_state_sha256"]}
        bundle_layers = parsed[key]["layers"]
        exported = export_integer_layers(qat)
        entry["bundle_equals_qat_export"] = all(
            np.array_equal(np.asarray(exported[layer][field]).astype(np.int64), np.asarray(value).astype(np.int64))
            for layer, fields in bundle_layers.items() for field, value in fields.items()) and set(exported) == set(bundle_layers)
        entry["meta_differences"] = meta_differences(parsed[key]["meta"], bundle_meta(qat, record))
        entry["meta_matches_qat"] = not entry["meta_differences"]
        manifest_model = ((manifest.get("provenance") or {}).get("models") or {}).get(key) or {}
        entry["manifest_provenance_matches"] = manifest_model.get("qat_state_sha256") == record["qat_state_sha256"]
        entry["bias_clamps"] = {**compact_bias_clamps(bias_clamp_report(qat)),
                                "allowed_by_manifest": bool((manifest_model.get("bias_clamps") or {}).get("allowed"))}
        encoding = record_box_encoding(record, f"{key}: {qat_dir}")
        entry["box_encoding_check"] = box_encoding_check(record)
        tensors, identity = read_rows(record["task"], built, split, verification_rows(qat.has_state, rows, chain),
                                      cache_dir=cache_dir, target_options={"coarse_box_encoding": encoding} if encoding else {})
        if not tensors:
            raise ValueError(f"{key}: no row of {split} could be encoded")
        entry["rows"] = identity
        cold = parity_qat_vs_executor(qat, tensors[:rows], layers=bundle_layers, warm_chain=False)
        entry["qat_vs_bundle_cold"] = {k: v for k, v in cold.items() if k != "per_sample"}
        if qat.has_state:
            warm = parity_qat_vs_executor(qat, tensors[:chain], layers=bundle_layers, warm_chain=True)
            entry["qat_vs_bundle_warm_chain"] = {k: v for k, v in warm.items() if k != "per_sample"}
            entry["warm_chain_cold_flags"] = [s["cold_start"] for s in warm["per_sample"]]
            entry["warm_chain_flags_ok"] = chain_flags_ok(entry["warm_chain_cold_flags"], chain)
            entry["saturation_warm_chain"] = chain_saturation(parsed[key]["graph"], bundle_layers, tensors[:chain])
        executor = IntegerExecutor(parsed[key]["graph"], bundle_layers)
        entry["golden"] = check_golden(bundle_dir, golden, key, parsed[key], executor)
        entry["official_integer_backend"] = official_comparison(parsed[key]["graph"], bundle_layers, executor, tensors, key,
                                                                rows=rows, chain=chain)
        entry["reference_model_spot_checks"] = reference_spot_checks(parsed[key]["graph"], bundle_layers, executor, oracles,
                                                                     tensors, rows=rows, samples=oracle_samples)
        report["models"][key] = entry
    report["verified_models"] = list(report["models"])
    report["summary"] = {key: _model_summary(entry) for key, entry in report["models"].items()}
    report["verdict"] = verify_verdict(report)
    return report


def parse_model_args(items: Sequence[str], parser: argparse.ArgumentParser) -> list[tuple[str, str]]:
    """``key=<qat dir>`` arguments in order; a malformed item or a repeated key is a usage error (audit fix 07/11/2026:
    the first version kept the last of two equal keys and read ``--model coarse`` as a key with an empty path)."""
    pairs: list[tuple[str, str]] = []
    for item in items:
        key, separator, path = item.partition("=")
        if not separator or not key or not path:
            parser.error(f"--model {item!r}: expected key=<qat dir>")
        if key in dict(pairs):
            parser.error(f"--model key {key!r} is given twice")
        pairs.append((key, path))
    return pairs


def run_finetune(args: argparse.Namespace, parser: argparse.ArgumentParser) -> None:
    """``finetune``: the data exactly as ``train_public`` loads it (same pins), then ``qat_finetune`` on the CPU, then a
    QAT directory of the DEV-best state (``<out>/qat_best``) for evaluation and the bundle."""
    from software.training.losses import build_loss
    from .coarse_box_b import DirectionBLoss
    from .train_public import load_data, parse_max_box
    code = code_identity()
    qat, record = load_qat(args.qat)
    task = record["task"]
    try:
        box_encoding = record_box_encoding(record, str(args.qat))
    except PolicyRefusal as error:
        parser.error(str(error))
    encoding = box_encoding or "linear"
    try:
        max_box = parse_max_box(args.coarse_max_box)
        options = dict(cache_dir=args.cache_dir, rc3_rows=not args.no_rc3_rows,
                       plate_regression_cells=args.plate_regression_cells, coarse_positive_cells=args.coarse_positive_cells,
                       coarse_central_radius=args.coarse_central_radius, coarse_max_box_px=max_box,
                       coarse_box_encoding=encoding)
        train = load_data(task, args.data, "internal_train", max_items=None, negative_ratio=args.negative_ratio,
                          ocr_corner_jitter=args.ocr_corner_jitter, **options)
        dev = load_data(task, args.data, "internal_validation", max_items=args.dev_limit, **options)
    except ValueError as error:
        parser.error(str(error))
    pins = {"approved_split_manifest_sha256": train.config["splits"]["sha256"],
            "approved_annotation_manifest_sha256": train.config["records"]["sha256"],
            "train_items": len(train), "dev_items": len(dev)}
    # the ranges qat_finetune enforces once the gate is open, checked before --print-pins too, so that the pre-gate call
    # of a gate script refuses what the run would refuse (the gate's step cap needs the open gate and stays in qat_finetune)
    from software.training.loop import PILOT_MAX_SECONDS
    if not (0 < args.max_seconds <= PILOT_MAX_SECONDS) or args.max_steps < 1:
        parser.error(f"--max-seconds must be in (0, {PILOT_MAX_SECONDS:g}] and --max-steps >= 1")
    if min(args.eval_every, args.batch_size) < 1 or not (math.isfinite(args.lr) and args.lr > 0):
        parser.error("--eval-every and --batch-size must be >= 1 and --lr finite and positive")
    if args.print_pins:
        print(json.dumps(pins, indent=1))
        return
    if args.out.exists():
        parser.error("--out exists; outputs are never overwritten")
    if args.coarse_loss != "partial":
        loss = DirectionBLoss(kind=args.coarse_loss, box_encoding=encoding, bce_weight=args.bce_weight,
                              iou_weight=args.iou_weight, l1_weight=args.box_l1_weight,
                              regression_weight=args.regression_weight)
    else:
        loss = build_loss(task, bce_weight=args.bce_weight, regression_weight=args.regression_weight)
    result = qat_finetune(qat, task, train, dev, args.out, steps=args.max_steps, lr=args.lr, max_seconds=args.max_seconds,
                          eval_every=args.eval_every, loss=loss, batch_size=args.batch_size,
                          data_order_seed=args.data_order_seed, box_encoding=box_encoding)
    best_path = args.out / ("qat_state_best.pt" if (args.out / "qat_state_best.pt").exists() else "qat_state_step0.pt")
    best = to_qat(build_graph_model(record["graph_id"]), record.get("observer_momentum", 0.9),
                  record.get("head_policy", "per_tensor"))
    best.load_state_dict(torch.load(best_path, map_location="cpu", weights_only=True))
    summary = {"argv": sys.argv, "code_identity": code, "start_qat": str(args.qat),
               "start_qat_state_sha256": record["qat_state_sha256"], "scales_source": SCALES_SOURCE_FINETUNE,
               "pins": pins, "data": args.data, "loss": getattr(loss, "describe", lambda: {"loss": type(loss).__name__})(),
               "result": result, "best_state": best_path.name}
    (args.out / "summary.json").write_text(json.dumps(summary, indent=1, sort_keys=True, default=str) + "\n")
    files = save_qat(args.out / "qat_best", best, {**{k: v for k, v in record.items()
                                                       if k not in ("qat_state_sha256", "scales_sha256")},
                                                    "scales_source": SCALES_SOURCE_FINETUNE, "code_identity": code,
                                                    "qat_finetune": {"run": str(args.out), "best_state": best_path.name,
                                                                     "best": result["best"], "steps": result["steps"],
                                                                     "status": result["status"], "lr": args.lr,
                                                                     "metric_notes": result["metric_notes"],
                                                                     "start_code_identity": record.get("code_identity"),
                                                                     "summary": "summary.json of the run directory "
                                                                                "(guards_kept, guards_not_kept, stop_conditions)"}})
    print(json.dumps({"status": result["status"], "steps": result["steps"], "best": result["best"] and
                      {k: result["best"][k] for k in ("step", "value")}, "qat_best": files}, default=str))


def run_calibrate(args: argparse.Namespace, parser: argparse.ArgumentParser) -> None:
    """``calibrate``: QAT model from FP32 weights, activation scales fitted on train rows, saved with its record. The box
    encoding of a coarse model comes from the record next to ``--state`` (``resolve_calibration_encoding``, F3)."""
    code = code_identity()
    encoding, provenance = None, None
    if args.task == "perception_coarse":
        try:
            encoding, provenance = resolve_calibration_encoding(args.state, args.box_encoding)
        except PolicyRefusal as error:
            parser.error(str(error))
    elif args.box_encoding is not None:
        parser.error("--box-encoding is for --task perception_coarse")
    try:
        qat = to_qat(load_fp32(args.task, args.state, args.graph), args.momentum, args.head_policy)
    except PolicyRefusal as error:
        parser.error(str(error))
    rows, identity = calibration_rows(args.task, args.built, args.rows or CALIBRATION_ROWS[args.task],
                                      cache_dir=args.cache_dir, target_options={"coarse_box_encoding": encoding} if encoding else {})
    started = time.monotonic()
    scales = calibrate_rows(qat, rows)
    record = {"task": args.task, "source_state": str(args.state), "source_state_sha256": sha256_file(args.state),
              "observer_momentum": args.momentum, "head_policy": args.head_policy,
              "calibration": {**identity, "batch": CALIBRATION_BATCH,
                              "stateful_frames_cold": qat.has_state, "seconds": time.monotonic() - started},
              "box_encoding": encoding, "box_encoding_source": None if provenance is None else provenance["source"],
              "box_encoding_record": None if provenance is None else provenance["record"],
              "scales_source": SCALES_SOURCE_PTQ, "code_identity": code,
              "qat_finetune": None, "owner_request": OWNER_REQUEST}
    files = save_qat(args.out, qat, record)
    print(json.dumps({"out": str(args.out), "files": files, "tensors_with_scale": len(scales)}, indent=1))


def run_bundle(args: argparse.Namespace, parser: argparse.ArgumentParser) -> None:
    """``bundle``: bundle.bin / .hex / manifest.json and the golden vectors from QAT directories. Every refusal (head
    policy, box encoding, bias bound, test split and, audit fix 07/11/2026 (second pass), a model none of whose golden rows
    can be encoded: its bundle would fail ``verify``) and the golden rows are settled BEFORE the first file is written."""
    from .int8_bundle import read_bundle, write_bundle
    code = code_identity()
    pairs = parse_model_args(args.model, parser)
    if args.golden_rows < 1:
        parser.error("--golden-rows must be >= 1")
    try:
        check_split_policy(args.golden_split, args.allow_test_split, "golden vectors")
        entries = [bundle_entry(key, path, allow_bias_clamp=args.allow_bias_clamp) for key, path in pairs]
    except PolicyRefusal as error:
        parser.error(str(error))
    rows, golden_inputs = {}, {}
    for key, _, _, _, _, record in entries:
        encoding = record_box_encoding(record)
        rows[key], golden_inputs[key] = read_rows(record["task"], args.golden_built, args.golden_split, args.golden_rows,
                                                  cache_dir=args.cache_dir,
                                                  target_options={"coarse_box_encoding": encoding} if encoding else {})
        if not rows[key]:                              # such a bundle would fail verify (NO_CASES): refuse it before writing
            parser.error(f"{key}: no row of {args.golden_split} could be encoded, so the bundle would carry no golden vector "
                         "for it; nothing was written")
    policy = {"split": args.golden_split, "test_split_allowed": bool(args.allow_test_split),
              "default": "internal_validation; public_test only with --allow-test-split"}
    provenance = finite_json({
        "owner_request": OWNER_REQUEST, "code_identity": code, "golden_inputs": {"policy": policy, "models": golden_inputs},
        "models": {key: bundle_provenance(dict(pairs)[key], qat, record, allow_bias_clamp=args.allow_bias_clamp)
                   for key, _, _, _, qat, record in entries}})
    files = write_bundle(args.out, [(k, g, l, m) for k, g, l, m, _, _ in entries], provenance)
    parsed = read_bundle(args.out)
    golden = golden_vectors(args.out, parsed, rows, inputs=golden_inputs, policy=policy)
    print(json.dumps({"files": files, "golden_cases": {k: len(v["cases"]) for k, v in golden["models"].items()},
                      "golden_split": args.golden_split}, indent=1))


def run_verify(args: argparse.Namespace, parser: argparse.ArgumentParser) -> int:
    """``verify``: ``verify_bundle`` and its report; the exit status is 1 when any check failed or the official check was
    skipped without ``--allow-official-skip`` (the report is written either way)."""
    sources = dict(parse_model_args(args.model, parser))
    try:
        report = verify_bundle(args.bundle, sources, args.built, args.split, rows=args.rows, chain=args.coarse_chain,
                               oracle_samples=args.oracle_samples, cache_dir=args.cache_dir, partial=args.partial,
                               allow_test_split=args.allow_test_split, allow_official_skip=args.allow_official_skip)
    except PolicyRefusal as error:
        parser.error(str(error))
    args.out.write_text(json.dumps(report, indent=1, sort_keys=True, default=str) + "\n")
    print(json.dumps({"summary": report["summary"], "verdict": report["verdict"]}, indent=1, default=str))
    if not report["verdict"]["ok"]:
        print("verify: FAILED: " + "; ".join(report["verdict"]["failures"]), file=sys.stderr)
        return 1
    return 0


def run_evaluate(args: argparse.Namespace, parser: argparse.ArgumentParser) -> None:
    try:
        report = evaluate_int8(args.qat, args.built, args.split, limit=args.limit, cache_dir=args.cache_dir,
                               ocr_qat=args.ocr_qat, plate_regression_cells=args.plate_regression_cells, iou=args.iou,
                               fp32=not args.skip_fp32)
    except PolicyRefusal as error:
        parser.error(str(error))
    args.out.write_text(json.dumps(report, indent=1, sort_keys=True, default=str) + "\n")
    print(json.dumps(report["summary"], indent=1, default=str))


def run_parity(args: argparse.Namespace, parser: argparse.ArgumentParser) -> None:
    """``parity``: exact QAT-vs-executor parity and the FP32-vs-INT8 statistics of the pre-fine-tune source state (and,
    for a fine-tuned directory, of its own master weights) on rows of a role (the held-out ``public_test`` only with
    ``--allow-test-split``, audit fix 07/11/2026, F22 / F54: parity is an arithmetic check and needs no test image); report
    only, the exit status stays 0."""
    code = code_identity()
    try:
        check_split_policy(args.split, args.allow_test_split, "parity")
        qat, record = load_qat(args.qat)
        fp32, fp32_identity = load_fp32_source(record)
        encoding = record_box_encoding(record, str(args.qat))
    except PolicyRefusal as error:
        parser.error(str(error))
    tensors, identity = read_rows(record["task"], args.built, args.split, args.rows, cache_dir=args.cache_dir,
                                  target_options={"coarse_box_encoding": encoding} if encoding else {})
    if not tensors:                                   # an exact parity of zero rows would read 'all_exact: true'
        parser.error(f"no row of {args.split} could be encoded: nothing was compared")
    exact = parity_qat_vs_executor(qat, tensors)
    report = {"qat": str(args.qat), "qat_state_sha256": record["qat_state_sha256"], "split": args.split,
              "test_split_allowed": bool(args.allow_test_split), "rows": len(tensors), "rows_identity": identity,
              "head_policy": record.get("head_policy", "per_tensor"),
              "scales_source": scales_source_of(record), "code_identity": code,
              "exact": {k: v for k, v in exact.items() if k != "per_sample"},
              "exact_per_sample_mismatches": [s["mismatches"] for s in exact["per_sample"]],
              "fp32_vs_int8": fp32_vs_int8(fp32, qat, tensors, variant="fp32_source_state", identity=fp32_identity)}
    if record.get("qat_finetune") is not None:
        report["fp32_master_vs_int8"] = fp32_vs_int8(
            MasterWeightsFP32(qat), qat, tensors, variant="fp32_master_weights",
            identity={"kind": "fp32_master_weights", "qat_state_sha256": record["qat_state_sha256"]})
    if qat.graph_id in OFFICIAL_BACKEND_GRAPHS:
        # IntegerGraphModel admits only the four v1 graphs with their release numeric package, which pins
        # configs/model_training.json among its sources: while a training gate is open it refuses to load. Only that
        # identity refusal is a skipped comparison (with its own message); any other error is raised.
        from software.training.parity import compare_qat_vs_integer
        try:
            official = compare_qat_vs_integer(qat, [input_codes(t) for t in tensors])
            report["official_integer_backend"] = {"state": "compared", **{k: v for k, v in official.items() if k != "samples"}}
        except ValueError as error:
            if not is_official_refusal(error):
                raise
            report["official_integer_backend"] = {"state": "skipped", "refusal": str(error)}
    else:
        report["official_integer_backend"] = {"state": "not_applicable",
                                              "reason": "the release numeric package admits the four v1 graphs only"}
    args.out.write_text(json.dumps(report, indent=1, sort_keys=True, default=str) + "\n")
    print(json.dumps({"exact": report["exact"], "official": report.get("official_integer_backend")}, indent=1,
                     default=str)[:4000])


# ------------------------------------------------------------------------------------------------ command line
def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    ptq = sub.add_parser("calibrate", help="QAT model from FP32 weights, calibrated on train rows")
    ptq.add_argument("--task", required=True)
    ptq.add_argument("--state", type=Path, required=True)
    ptq.add_argument("--graph")
    ptq.add_argument("--built", type=Path, required=True)
    ptq.add_argument("--cache-dir", type=Path)
    ptq.add_argument("--rows", type=int)
    ptq.add_argument("--momentum", type=float, default=0.9)
    ptq.add_argument("--box-encoding", choices=BOX_ENCODINGS, default=None,
                     help="coarse size channels of --state: linear or Direction B/C log. Default: the encoding recorded next "
                          "to --state (the run's summary.json or direction_b_options.json, or a qat_record.json); a value that contradicts the record is "
                          "refused and a state with no record needs this flag (it becomes the decode contract of the bundle)")
    ptq.add_argument("--head-policy", choices=HEAD_POLICIES, default="per_tensor",
                     help="raw head weight scale: per_tensor (QATGraphModel) or per_channel (PerChannelHeadQAT; plate and "
                          "coarse only: helmet and OCR take argmax on the raw S32 and need one common unit)")
    ptq.add_argument("--threads", type=int, default=4)
    ptq.add_argument("--out", type=Path, required=True)
    par = sub.add_parser("parity", help="exact QAT-vs-executor parity and FP32-vs-INT8 statistics on rows of a role")
    par.add_argument("--qat", type=Path, required=True)
    par.add_argument("--built", type=Path, required=True)
    par.add_argument("--split", default="internal_validation")
    par.add_argument("--allow-test-split", action="store_true",
                     help="read the held-out public_test role for the parity rows (recorded in the report)")
    par.add_argument("--rows", type=int, default=8)
    par.add_argument("--cache-dir", type=Path)
    par.add_argument("--threads", type=int, default=4)
    par.add_argument("--out", type=Path, required=True)
    fin = sub.add_parser("finetune", help="bounded QAT fine-tune of a calibrated QAT model (needs the open, bound gate)")
    fin.add_argument("--qat", type=Path, required=True, help="calibrated QAT directory (the start)")
    fin.add_argument("--data", action="append", required=True, help="as train_public: rc3 and/or public:<built>")
    fin.add_argument("--no-rc3-rows", action="store_true")
    fin.add_argument("--cache-dir", type=Path)
    fin.add_argument("--max-steps", type=int, required=True)
    fin.add_argument("--max-seconds", type=float, default=1800.0)
    fin.add_argument("--lr", type=float, required=True)
    fin.add_argument("--batch-size", type=int, default=8)
    fin.add_argument("--eval-every", type=int, default=500)
    fin.add_argument("--dev-limit", type=int)
    fin.add_argument("--negative-ratio", type=float)
    fin.add_argument("--plate-regression-cells", choices=("centre", "inside"), default="centre")
    fin.add_argument("--ocr-corner-jitter", type=float, default=0.0)
    fin.add_argument("--coarse-positive-cells", choices=("centre", "central"), default="centre")
    fin.add_argument("--coarse-central-radius", type=int)
    fin.add_argument("--coarse-max-box")
    fin.add_argument("--coarse-loss", choices=("partial", "giou", "ciou"), default="partial")
    fin.add_argument("--iou-weight", type=float, default=1.0)
    fin.add_argument("--box-l1-weight", type=float, default=0.0)
    fin.add_argument("--bce-weight", type=float, default=1.0)
    fin.add_argument("--regression-weight", type=float, default=1.0)
    fin.add_argument("--data-order-seed", type=int, default=1741)
    fin.add_argument("--print-pins", action="store_true")
    fin.add_argument("--threads", type=int, default=3)
    fin.add_argument("--out", type=Path, required=True)
    bun = sub.add_parser("bundle", help="write bundle.bin/.hex/manifest.json and golden vectors from QAT directories")
    bun.add_argument("--model", action="append", required=True, help="key=<qat dir>, in bundle order")
    bun.add_argument("--golden-built", type=Path, required=True)
    bun.add_argument("--golden-split", default="internal_validation",
                     help="role of the golden input rows (default internal_validation; public_test needs --allow-test-split)")
    bun.add_argument("--allow-test-split", action="store_true",
                     help="read the held-out public_test role for the golden inputs (recorded in the manifest)")
    bun.add_argument("--allow-bias-clamp", action="store_true",
                     help="bundle a model whose S32 bias codes are clamped or can leave S32 (refused by default; recorded)")
    bun.add_argument("--golden-rows", type=int, default=2)
    bun.add_argument("--cache-dir", type=Path)
    bun.add_argument("--threads", type=int, default=4)
    bun.add_argument("--out", type=Path, required=True)
    ver = sub.add_parser("verify", help="B11 evidence on a written bundle: reread, QAT-vs-bundle exactness, meta, golden "
                                        "vectors, official backend (v1 graphs, gate closed), reference-model spot checks; "
                                        "exits 1 when a check fails")
    ver.add_argument("--bundle", type=Path, required=True)
    ver.add_argument("--model", action="append", required=True,
                     help="key=<qat dir> (the source of each model; every model of the bundle needs one)")
    ver.add_argument("--partial", action="store_true",
                     help="allow models of the bundle without a --model (the report says complete: false)")
    ver.add_argument("--built", type=Path, required=True)
    ver.add_argument("--split", default="internal_validation")
    ver.add_argument("--allow-test-split", action="store_true",
                     help="read the held-out public_test role for the verification rows (recorded in the report)")
    ver.add_argument("--allow-official-skip", action="store_true",
                     help="do not fail when the official integer backend comparison is skipped (recorded in the report)")
    ver.add_argument("--rows", type=int, default=8)
    ver.add_argument("--coarse-chain", type=int, default=4, help="coarse: frames of the warm P4 chain check (>= 2)")
    ver.add_argument("--oracle-samples", type=int, default=24)
    ver.add_argument("--cache-dir", type=Path)
    ver.add_argument("--threads", type=int, default=4)
    ver.add_argument("--out", type=Path, required=True)
    eva = sub.add_parser("evaluate", help="INT8 (exact, float64 QAT) and FP32 task metrics with the evaluate_public meters")
    eva.add_argument("--qat", type=Path, required=True)
    eva.add_argument("--built", type=Path, required=True)
    eva.add_argument("--split", default="internal_validation", choices=("internal_validation", "public_test"))
    eva.add_argument("--limit", type=int)
    eva.add_argument("--cache-dir", type=Path)
    eva.add_argument("--ocr-qat", type=Path, help="plate: end-to-end reading with this QAT OCR (and its FP32 source)")
    eva.add_argument("--plate-regression-cells", choices=("centre", "inside"), default="centre",
                     help="no effect (kept for the as-run command lines): the plate is measured end to end")
    eva.add_argument("--iou", type=float, default=0.5)
    eva.add_argument("--skip-fp32", action="store_true")
    eva.add_argument("--threads", type=int, default=4)
    eva.add_argument("--out", type=Path, required=True)
    return parser


def main(argv: Sequence[str] | None = None) -> None:
    parser = build_parser()
    args = parser.parse_args(argv)
    torch.set_num_threads(args.threads)
    if args.command == "finetune":
        run_finetune(args, parser)
        return
    if args.out.exists():
        parser.error("--out exists; outputs are never overwritten")
    runner = {"calibrate": run_calibrate, "bundle": run_bundle, "verify": run_verify, "evaluate": run_evaluate,
              "parity": run_parity}[args.command]
    status = runner(args, parser)
    if status:
        raise SystemExit(status)


if __name__ == "__main__":
    main()
