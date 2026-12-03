"""Parity checks for a QAT model: exact against the integer backend, and FP32 versus INT8.

``compare_qat_vs_integer`` runs the QAT graph in float64 and ``IntegerGraphModel`` on the same
S8 inputs and reports, per node, how many elements differ (the expectation is zero everywhere).
``compare_fp32_vs_int8`` measures the quantisation error of the same master weights in real
units and on task decisions. Results are plain JSON-able dicts. ``proposed_thresholds`` are
proposals for a later review: nothing here decides pass or fail, qualifies a numeric package,
or prints recognised text (decoded symbols stay class indices).
"""
from __future__ import annotations

from typing import Any, Sequence

import numpy as np
import torch
from torch import Tensor

from software.ml.losses import CHANNEL_LOSSES, OCR_BLANK
from software.ml.model import FrameContext, IntegerForwardResult
from software.training.export import make_integer_model
from software.training.qat_model import QATGraphModel, QATTrace
from software.training.quant import quantise_input

PARITY_EPOCH = "qat_parity"
FRAME_PERIOD_NS = 33_333_333
QUANTILES = (0.5, 0.9, 0.99)


def _frame(model: QATGraphModel, index: int) -> FrameContext | None:
    return FrameContext(PARITY_EPOCH, index, (index + 1) * FRAME_PERIOD_NS) if model.has_state else None


def _admit(model: QATGraphModel, inputs: Sequence[Any]) -> None:
    if model.update_scales:
        raise ValueError("QAT_SCALES_NOT_FROZEN")
    if len(inputs) == 0:
        raise ValueError("PARITY_INPUTS_EMPTY")


def _difference(qat: Tensor, reference: np.ndarray) -> dict[str, Any]:
    delta = np.abs(qat[0].numpy() - reference.astype(np.float64))
    return {"elements": int(delta.size), "mismatches": int((delta != 0).sum()),
            "max_abs_diff": float(delta.max())}


def _compare_sample(qat: QATTrace, reference: IntegerForwardResult) -> dict[str, Any]:
    nodes = {name: _difference(qat.nodes[name], values) for name, values in reference.intermediates.items()}
    accumulators = {name: _difference(qat.accumulators[name], values)
                    for name, values in reference.raw_accumulators.items()}
    state = None
    if qat.state is not None:
        state = _difference(qat.state.membrane, reference.pending_state)
        state.update(spike_count=int(reference.state_stats["spike_count"]),
                     cold_start=bool(reference.state_stats["cold_start"]),
                     cold_start_matches=bool(reference.state_stats["cold_start"] == qat.state_stats["cold_start"]))
    groups = [*nodes.values(), *accumulators.values(), *([state] if state else [])]
    return {"nodes": nodes, "accumulators": accumulators, "state": state,
            "mismatches": sum(item["mismatches"] for item in groups),
            "max_abs_diff": max(item["max_abs_diff"] for item in groups)}


def compare_qat_vs_integer(model: QATGraphModel, inputs: Sequence[np.ndarray]) -> dict[str, Any]:
    """QAT float64 against the integer backend on identical S8 CHW inputs (int8 arrays).

    Stateful graphs treat ``inputs`` as consecutive frames of one epoch with a commit after
    each frame, so the LIF state and cold/warm handling are compared too.
    """
    _admit(model, inputs)
    integer = make_integer_model(model)
    samples, state = [], None
    with torch.no_grad():
        for index, codes in enumerate(inputs):
            if type(codes) is not np.ndarray or codes.dtype != np.int8:
                raise TypeError("PARITY_INPUT_INT8_ARRAY")
            frame = _frame(model, index)
            x = torch.from_numpy(codes.astype(np.float64) / 128.0).unsqueeze(0)
            qat = model.forward_codes(x, state=state, frame=frame, trace=True)
            reference = integer.forward(codes, frame=frame, trace=True)
            samples.append({"index": index, **_compare_sample(qat, reference)})
            if model.has_state:
                state = qat.state.commit()
                integer.commit(reference, downstream_committed=True)
    return {"comparison": "QAT_FLOAT64_VS_INTEGER_BACKEND", "graph_id": model.graph_id,
            "graph_sha256": model.graph_sha256, "package_sha256": integer.package_sha256,
            "parameters_sha256": integer.parameters_sha256, "samples": samples,
            "total_mismatches": sum(sample["mismatches"] for sample in samples),
            "max_abs_diff": max(sample["max_abs_diff"] for sample in samples),
            "all_nodes_exactly_equal": all(sample["mismatches"] == 0 for sample in samples)}


def greedy_ctc_symbols(scores: np.ndarray) -> tuple[int, ...]:
    """Accepted greedy CTC rule over [T, classes] scores.

    The winner is the highest score, the lowest class index on ties. Blank (35) is never emitted
    but does update the previous symbol, so A, blank, A emits AA. Returns class indices only.
    """
    emitted, previous = [], OCR_BLANK
    for winner in np.argmax(scores, axis=1).tolist():
        if winner != OCR_BLANK and winner != previous:
            emitted.append(winner)
        previous = winner
    return tuple(emitted)


def _finite(value: float) -> float | None:
    return float(value) if np.isfinite(value) else None


def _pearson(left: np.ndarray, right: np.ndarray) -> float | None:
    left, right = left.ravel(), right.ravel()
    if left.size < 2 or left.std() == 0.0 or right.std() == 0.0:
        return None
    return _finite(np.corrcoef(left, right)[0, 1])


def _head_metrics(fp32: np.ndarray, int8: np.ndarray, unit: float, weights: np.ndarray) -> dict[str, Any]:
    error = np.abs(int8 - fp32)
    peak_codes = np.abs(weights.astype(np.int64)).reshape(weights.shape[0], -1).max(axis=1)
    peak, mean_level = float(np.abs(fp32).max()), float(np.abs(fp32).mean())
    channel_pearson = [_pearson(fp32[:, c], int8[:, c]) for c in range(fp32.shape[1])]
    valid = [value for value in channel_pearson if value is not None]
    return {"elements": int(fp32.size), "head_unit": unit, "fp32_max_abs": peak, "fp32_mean_abs": mean_level,
            # One weight scale per head: a channel far below the largest keeps only a few weight levels.
            "weight_peak_code_per_channel": peak_codes.tolist(), "min_weight_peak_code": int(peak_codes.min()),
            "max_abs_error": float(error.max()), "mean_abs_error": float(error.mean()),
            "relative_max_error": _finite(error.max() / peak) if peak > 0.0 else None,
            "relative_mean_error": _finite(error.mean() / mean_level) if mean_level > 0.0 else None,
            "pearson": _pearson(fp32, int8), "min_channel_pearson": min(valid) if valid else None}


def _objectness(fp32: np.ndarray, int8: np.ndarray, channels: tuple[int, ...]) -> dict[str, Any]:
    left, right = fp32[:, list(channels)], int8[:, list(channels)]
    thresholds = {"0": 0.0, **{f"fp32_q{int(q * 100)}": float(np.quantile(left, q)) for q in QUANTILES}}
    return {"channels": list(channels), "pearson": _pearson(left, right),
            "fp32_positive_rate": float((left > 0).mean()), "int8_positive_rate": float((right > 0).mean()),
            "threshold_agreement": {
                name: {"threshold": value, "fraction": float(((left > value) == (right > value)).mean())}
                for name, value in thresholds.items()}}


def _task_metrics(task: str, fp32: dict[str, np.ndarray], int8: dict[str, np.ndarray]) -> dict[str, Any]:
    if task == "helmet_roi96":
        left, right = (v["logits"].reshape(-1, 3).argmax(axis=1) for v in (fp32, int8))
        return {"helmet_argmax": {"agree": int((left == right).sum()), "total": int(left.size),
                                  "fp32_classes_seen": sorted(set(left.tolist())),
                                  "int8_classes_seen": sorted(set(right.tolist()))}}
    if task == "ocr_line32x160":
        left, right = ([greedy_ctc_symbols(row) for row in v["ctc_head"][:, :, 0, :].transpose(0, 2, 1)]
                       for v in (fp32, int8))
        winners = [(a.argmax(0) == b.argmax(0)).mean() for a, b in
                   zip(fp32["ctc_head"][:, :, 0, :], int8["ctc_head"][:, :, 0, :])]
        return {"ocr_ctc": {"exact_match": sum(a == b for a, b in zip(left, right)), "total": len(left),
                            "mean_emitted_length_fp32": float(np.mean([len(a) for a in left])),
                            "mean_emitted_length_int8": float(np.mean([len(b) for b in right])),
                            "timestep_winner_agreement": float(np.mean(winners))}}
    return {"objectness": {head: _objectness(fp32[head], int8[head], CHANNEL_LOSSES[head]["bce"])
                           for head in fp32 if head in CHANNEL_LOSSES}}


def _proposals(task: str) -> dict[str, dict[str, Any]]:
    proposals = {
        "head_relative_mean_error_max": {"value": 0.05, "rationale":
            "Mean abs head error over mean abs FP32 head; a starting point to recalibrate on trained weights."},
        "head_pearson_min": {"value": 0.99, "rationale":
            "Per-head correlation of INT8 with FP32 values; 0.99 keeps shared variance above 98% (proposal)."}}
    if task == "helmet_roi96":
        proposals["helmet_argmax_agreement_min"] = {"value": 0.95, "rationale":
            "Class decision changes caused by quantisation alone should stay rare (proposal)."}
    if task == "ocr_line32x160":
        proposals["ocr_ctc_exact_match_min"] = {"value": 0.95, "rationale":
            "Decoded index sequences are compared exactly, so any single-symbol flip counts (proposal)."}
    if task in ("plate_roi128x192", "perception_coarse"):
        proposals["objectness_sign_agreement_min"] = {"value": 0.98, "rationale":
            "Logit sign is the BCE decision boundary; agreement of the stored decision should be high (proposal)."}
    return proposals


def compare_fp32_vs_int8(model: QATGraphModel, inputs: Sequence[Tensor]) -> dict[str, Any]:
    """FP32 DevGraphModel (same master weights) against the integer backend, in real units.

    ``inputs`` are float32 NCHW tensors on the loader grid ((U8 - 128) / 128). Stateful graphs
    take single frames and treat the sequence as consecutive frames of one epoch.
    """
    _admit(model, inputs)
    integer = make_integer_model(model)
    parameters = model.integer_parameters()
    units = parameters.scales
    head_layers = {node["output"]: node["name"] for node in model.graph["layers"]}
    heads = [output["id"] for output in model.graph["outputs"]]
    fp32: dict[str, list[np.ndarray]] = {head: [] for head in heads}
    int8: dict[str, list[np.ndarray]] = {head: [] for head in heads}
    state = None
    with torch.no_grad():
        for index, x in enumerate(inputs):
            frame = _frame(model, index)
            result = model.forward_fp32(x.float(), state=state, frame=frame)
            state = result.state.commit() if result.state is not None else None
            for head in heads:
                fp32[head].append(result.outputs[head].double().numpy())
            codes = quantise_input(x.double()).numpy().astype(np.int8)
            for sample in codes:
                reference = integer.forward(sample, frame=frame)
                if model.has_state:
                    integer.commit(reference, downstream_committed=True)
                for head in heads:
                    int8[head].append(reference.outputs[head].astype(np.float64)[None] * units[head])
    left = {head: np.concatenate(values) for head, values in fp32.items()}
    right = {head: np.concatenate(values) for head, values in int8.items()}
    return {"comparison": "FP32_MASTER_WEIGHTS_VS_INTEGER_BACKEND", "graph_id": model.graph_id,
            "samples": int(next(iter(left.values())).shape[0]), "parameters_sha256": integer.parameters_sha256,
            "heads": {head: _head_metrics(left[head], right[head], units[head],
                                          parameters.layers[head_layers[head]]["weights"]) for head in heads},
            "task": _task_metrics(model.semantic_task_id, left, right),
            "proposed_thresholds": _proposals(model.semantic_task_id)}
