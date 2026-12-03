"""Quantisation-aware execution of a dev graph with the integer backend's arithmetic.

``QATGraphModel`` is a ``DevGraphModel`` (same node modules, same FP32 master parameters)
whose ``forward`` fake-quantises every node so that, evaluated in float64, each tensor is
bit-identical to ``software.ml.model.IntegerGraphModel`` fed the exported integer layers.
Float32 is the training mode and runs the same code: requant products are formed in float64, so it
leaves the integer result only if a conv partial sum exceeds 2**24 (very large S32 biases).

Scale policy: the input has scale 1/128; each requantised conv/ADD output has one per-tensor
scale (EMA of max-abs / 127, see ``ActivationObserver``); spikes have scale 1; upsample and
means keep the input scale. Conv weights are int8 per output channel, raw heads use one weight
scale per tensor so all head channels share one accumulator unit. Bias is S32 at weight scale
times input scale. Requant and ADD multipliers are ``ratio_to_mult_shift`` of the real ratios
and are re-derived from the master weights on every forward.

P4: the membrane lives in integer S16 state units equal to the p4_current code scale; the
current alignment is ``current_to_state`` (identity: M=1, shift=0), the threshold is the FP32
real-unit threshold divided by the state unit and rounded to 1..32767. Leak is floor(old/8),
the spike surrogate is the existing fast sigmoid evaluated on the real-unit distance.

Host training aid; it grants no training authority and qualifies no hardware numeric contract.
"""
from __future__ import annotations

from collections import Counter
from dataclasses import dataclass
from typing import Any, Iterable

import numpy as np
import torch
from torch import Tensor, nn
from torch.nn import functional as F

from software.ml.dev_graphs import load_dev_graph_tables
from software.ml.integer_ops import S8_MAX, S8_MIN, S16_MAX, S16_MIN, S32_MAX
from software.ml.model import FrameContext, ForwardResult, P4State, _HardSpike
from software.training.dev_model import DevGraphModel
from software.training.quant import (INPUT_SCALE, ActivationObserver, floor_ste, quantise_conv_parameters,
                                     quantise_input, ratio_to_mult_shift, rne_requant, round_ste)

CONV_OPS = ("conv2d", "conv2d_spike_accumulate")
CALIBRATION_FRAME_PERIOD_NS = 33_333_333
_CHANNELS = (1, -1, 1, 1)


@dataclass(frozen=True)
class QATTrace:
    """Integer-code view of one forward: what the integer backend is compared against."""

    heads: dict[str, Tensor]         # raw S32 head accumulators (integer-valued floats)
    units: dict[str, float]          # real value of one head accumulator step
    nodes: dict[str, Tensor]         # every node output in code domain; empty unless trace=True
    accumulators: dict[str, Tensor]  # conv S32 accumulators before requant; empty unless trace=True
    scales: dict[str, float]         # real value of one code for every tensor id (and the state id)
    state: P4State | None            # pending membrane in S16 state units, like GraphModel
    state_stats: dict[str, Any]


@dataclass(frozen=True)
class IntegerParameters:
    """Frozen-scale integer layers (int64 arrays, field names of the integer backend) and scales."""

    layers: dict[str, dict[str, np.ndarray]]
    scales: dict[str, float]


class QATGraphModel(DevGraphModel):
    numeric_status = {
        "mode": "QAT_FAKE_QUANT_FOLLOWS_INTEGER_BACKEND",
        "exactness": "bit-identical to IntegerGraphModel in float64; float32 too while conv sums stay below 2**24",
        "scales": "activation per tensor (EMA max-abs/127), conv weight per output channel, raw head weight per tensor",
        "trained_model": False,
        "training_authorized": False,
    }

    def __init__(self, graph: dict[str, Any], *, observer_momentum: float = 0.9) -> None:
        super().__init__(graph)
        self.update_scales = False   # True: observers track the current batch before it is quantised
        self.observers = nn.ModuleDict({
            node["output"]: ActivationObserver(observer_momentum) for node in self.graph["layers"]
            if node["op"] == "add_requant_align" or (node["op"] in CONV_OPS and node["requant"])})

    @classmethod
    def from_dev_model(cls, model: DevGraphModel, **kwargs: Any) -> QATGraphModel:
        """Copy the FP32 master parameters; the observers start uncalibrated."""
        qat = cls(model.graph, **kwargs)
        result = qat.load_state_dict(model.state_dict(), strict=False)
        if result.unexpected_keys or any(not key.startswith("observers.") for key in result.missing_keys):
            raise ValueError("QAT_FP32_PARAMETER_MISMATCH")
        return qat

    def reset_observers(self) -> None:
        for observer in self.observers.values():
            observer.reset()

    def forward_fp32(self, x: Tensor, *, state: P4State | None = None, frame: FrameContext | None = None,
                     zero_spike_ablation: bool = False) -> ForwardResult:
        """The FP32 relaxation of the same master weights (no quantisation)."""
        return DevGraphModel.forward(self, x, state=state, frame=frame, zero_spike_ablation=zero_spike_ablation)

    def forward(self, x: Tensor, *, state: P4State | None = None, frame: FrameContext | None = None,
                zero_spike_ablation: bool = False) -> ForwardResult:
        """Head accumulators in real units (acc * unit), so the existing losses apply unchanged."""
        trace = self.forward_codes(x, state=state, frame=frame, zero_spike_ablation=zero_spike_ablation)
        outputs = {name: code * trace.units[name] for name, code in trace.heads.items()}
        if self.semantic_task_id == "ocr_line32x160":
            outputs["ctc_logits_tnc"] = outputs["ctc_head"].squeeze(2).permute(2, 0, 1)
        return ForwardResult(outputs, trace.state, trace.state_stats)

    def forward_codes(self, x: Tensor, *, state: P4State | None = None, frame: FrameContext | None = None,
                      zero_spike_ablation: bool = False, trace: bool = False) -> QATTrace:
        """Run the graph on integer codes; ``trace=True`` keeps every node output and accumulator."""
        self._admit(x, state, frame, zero_spike_ablation)
        input_id = self.graph["input"]["id"]
        values = {input_id: quantise_input(x)}
        scales = {input_id: INPUT_SCALE}
        nodes: dict[str, Tensor] = {}
        accumulators: dict[str, Tensor] = {}
        stats: dict[str, Any] = {
            "numeric_mode": "QAT_FLOAT64" if x.dtype == torch.float64 else "QAT_FLOAT32",
            "timestep_count": int(self.has_state)}
        pending: P4State | None = None
        remaining = Counter(source for node in self.graph["layers"] for source in node["inputs"])
        public_ids = {output["id"] for output in self.graph["outputs"]}
        for node in self.graph["layers"]:
            op, out_id = node["op"], node["output"]
            args = [values[source] for source in node["inputs"]]
            in_scales = [scales[source] for source in node["inputs"]]
            module = self.nodes[node["name"]]
            if op in CONV_OPS:
                out, accumulator, scale = self._conv(node, module, args[0], in_scales[0])
                if trace:
                    accumulators[out_id] = accumulator
            elif op == "recurrent_lif":
                assert frame is not None
                old, reason = self._old_state(x, state, frame)
                out, membrane, lif_stats = self._lif(module, args[0], in_scales[0], old, zero_spike_ablation)
                pending = P4State(membrane, False, frame.epoch, frame.frame_id, frame.pts_ns,
                                  "awaiting_frame_commit", True)
                stats.update(lif_stats, cold_start=bool(reason), reset_reason=reason)
                scales[node["state"]["id"]], scale = in_scales[0], 1.0
            elif op == "add_requant_align":
                out, scale = self._add(node, args, in_scales)
            elif op == "mean_fixed_6x6":    # positive half-up: (sum + 18) // 36
                out, scale = floor_ste((args[0].sum(dim=(-2, -1), keepdim=True) + 18.0) / 36.0), in_scales[0]
            elif op == "height_mean_fixed2":    # positive half-up: (x0 + x1 + 1) // 2
                out, scale = floor_ste((args[0].sum(dim=-2, keepdim=True) + 1.0) / 2.0), in_scales[0]
            else:
                out, scale = module(args[0]), in_scales[0]
            if tuple(out.shape[1:]) != tuple(node["output_shape_chw"]):
                raise RuntimeError(f"Dev output geometry failed at {node['name']}")
            values[out_id], scales[out_id] = out, scale
            if trace:
                nodes[out_id] = out
            for source in node["inputs"]:
                remaining[source] -= 1
                if remaining[source] == 0 and source not in public_ids:
                    del values[source]
        heads = {output["id"]: values[output["id"]] for output in self.graph["outputs"]}
        units = {output["id"]: scales[output["id"]] for output in self.graph["outputs"]}
        return QATTrace(heads, units, nodes, accumulators, scales, pending, stats)

    @torch.no_grad()
    def integer_parameters(self) -> IntegerParameters:
        """The integers ``forward_codes`` uses at the current master weights and frozen scales."""
        layers: dict[str, dict[str, np.ndarray]] = {}
        scales = {self.graph["input"]["id"]: INPUT_SCALE}
        for node in self.graph["layers"]:
            name, op, out_id = node["name"], node["op"], node["output"]
            in_scales = [scales[source] for source in node["inputs"]]
            module = self.nodes[name]
            scale = in_scales[0]
            if op in CONV_OPS:
                quant = quantise_conv_parameters(module.conv.weight, module.conv.bias, in_scales[0],
                                                 per_tensor=not node["requant"])
                layers[name] = {"weights": quant.weight.numpy().astype(np.int64)}
                if node["bias"]:
                    layers[name]["bias"] = quant.bias.numpy().astype(np.int64)
                if node["requant"]:
                    scale, multiplier, shift = self._requant_plan(node, quant.unit.numpy(), None)
                    layers[name].update(multipliers=multiplier, shifts=shift)
                else:
                    scale = float(quant.unit[0])
            elif op == "recurrent_lif":
                threshold = self._threshold(module, in_scales[0])
                multiplier, shift = self._current_alignment(module)
                layers[name] = {"thresholds": threshold.numpy().astype(np.int64),
                                "current_multipliers": multiplier, "current_shifts": shift}
                scales[node["state"]["id"]], scale = in_scales[0], 1.0
            elif op == "add_requant_align":
                scale, (left, right) = self._add_plan(node, in_scales, None)
                layers[name] = {"left_multipliers": left[0], "left_shifts": left[1],
                                "right_multipliers": right[0], "right_shifts": right[1]}
            scales[out_id] = scale
        return IntegerParameters(layers, scales)

    def _admit(self, x: Tensor, state: P4State | None, frame: FrameContext | None,
               zero_spike_ablation: bool) -> None:
        expected = tuple(self.graph["input"]["shape_chw"])
        if (not isinstance(x, Tensor) or x.ndim != 4 or tuple(x.shape[1:]) != expected
                or x.dtype not in (torch.float32, torch.float64)):
            raise ValueError(f"Expected float32/float64 NCHW with CHW={expected}; got "
                             f"{tuple(x.shape)} / {x.dtype}")
        if x.shape[0] < 1 or not torch.isfinite(x).all():
            raise ValueError("Input batch must be nonempty and finite")
        if not self.has_state and (state is not None or frame is not None or zero_spike_ablation):
            raise ValueError("ROI graphs do not update or accept P4 state")
        if self.has_state and (x.shape[0] != 1 or frame is None):
            raise ValueError("Stateful graph requires exactly one camera frame and explicit FrameContext")

    def _requant_plan(self, node: dict[str, Any], unit: np.ndarray, peak: float | None
                      ) -> tuple[float, np.ndarray, np.ndarray]:
        observer = self.observers[node["output"]]
        if peak is not None:
            observer.update(peak)
        scale = observer.scale()
        return (scale, *ratio_to_mult_shift(unit / scale))

    def _add_plan(self, node: dict[str, Any], in_scales: list[float], peak: float | None
                  ) -> tuple[float, tuple[tuple[np.ndarray, np.ndarray], tuple[np.ndarray, np.ndarray]]]:
        observer = self.observers[node["output"]]
        if peak is not None:
            observer.update(peak)
        scale = observer.scale()
        channels = node["output_shape_chw"][0]
        left, right = (ratio_to_mult_shift(np.full(channels, branch / scale)) for branch in in_scales)
        return scale, (left, right)

    @staticmethod
    def _current_alignment(module: nn.Module) -> tuple[np.ndarray, np.ndarray]:
        """(M, shift) per channel of ``current_to_state``; the identity gain 1 gives M=1, shift=0."""
        return ratio_to_mult_shift(module.current_to_state.detach().double().numpy())

    def _threshold(self, module: nn.Module, state_unit: float) -> Tensor:
        """Integer thresholds 1..32767 from the FP32 real-unit threshold (straight-through)."""
        return round_ste(module.effective_threshold().double() / state_unit).clamp(1, S16_MAX)

    def _conv(self, node: dict[str, Any], module: nn.Module, code: Tensor, in_scale: float
              ) -> tuple[Tensor, Tensor, float]:
        conv = module.conv
        quant = quantise_conv_parameters(conv.weight, conv.bias, in_scale, per_tensor=not node["requant"])
        accumulator = F.conv2d(code, quant.weight.to(code.dtype), quant.bias.to(code.dtype),
                               conv.stride, conv.padding, 1, conv.groups)
        if bool(accumulator.detach().abs().amax() > S32_MAX):
            raise OverflowError("QAT_ACC_OVERFLOW")
        if not node["requant"]:
            return accumulator, accumulator, float(quant.unit[0])
        relu = node["activation"] == "relu"
        peak = None
        if self.update_scales:
            seen = accumulator.detach().amax(dim=(0, 2, 3)).clamp_min(0.0) if relu else \
                accumulator.detach().abs().amax(dim=(0, 2, 3))
            peak = float((seen.double() * quant.unit).amax())
        scale, multiplier, shift = self._requant_plan(node, quant.unit.numpy(), peak)
        out = rne_requant(accumulator, multiplier.reshape(_CHANNELS), shift.reshape(_CHANNELS))
        return out.clamp(0 if relu else S8_MIN, S8_MAX), accumulator, scale

    def _add(self, node: dict[str, Any], codes: list[Tensor], in_scales: list[float]) -> tuple[Tensor, float]:
        peak = None
        if self.update_scales:
            total = codes[0].detach() * in_scales[0] + codes[1].detach() * in_scales[1]
            peak = float(total.abs().amax())
        scale, ((left_m, left_s), (right_m, right_s)) = self._add_plan(node, in_scales, peak)
        total = (rne_requant(codes[0], left_m.reshape(_CHANNELS), left_s.reshape(_CHANNELS)) +
                 rne_requant(codes[1], right_m.reshape(_CHANNELS), right_s.reshape(_CHANNELS)))
        return total.clamp(S8_MIN, S8_MAX), scale

    def _lif(self, module: nn.Module, current: Tensor, state_unit: float, old: Tensor,
             zero_spike_ablation: bool) -> tuple[Tensor, Tensor, dict[str, Any]]:
        multiplier, shift = self._current_alignment(module)
        threshold = self._threshold(module, state_unit).to(current.dtype).view(_CHANNELS)
        aligned = rne_requant(current, multiplier.reshape(_CHANNELS), shift.reshape(_CHANNELS))
        integrated = old - floor_ste(old / (1 << module.leak_shift)) + aligned
        voltage = integrated.clamp(S16_MIN, S16_MAX)
        # The fast-sigmoid surrogate acts on the real-unit distance, as in the FP32 model.
        spikes = _HardSpike.apply((voltage - threshold) * state_unit)
        membrane = voltage - spikes * threshold
        detached, unclamped = spikes.detach(), integrated.detach()
        stats = {
            "spike_count": int(detached.sum().item()), "spike_elements": spikes.numel(),
            "spike_rate": float(detached.mean().item()),
            "state_saturated_cells": int(((unclamped < S16_MIN) | (unclamped > S16_MAX)).sum().item()),
            "state_min": float(membrane.detach().min().item()), "state_max": float(membrane.detach().max().item()),
            "state_logical_INT16_bytes": 122880, "host_state_bytes": membrane.numel() * membrane.element_size(),
            "threshold_min": float(threshold.min().item()), "threshold_max": float(threshold.max().item()),
            "zero_spike_ablation": zero_spike_ablation, "state_commit_required": True}
        return (torch.zeros_like(spikes) if zero_spike_ablation else spikes), membrane, stats


def build_qat_model(graph_id: str, **kwargs: Any) -> QATGraphModel:
    tables = load_dev_graph_tables()
    if graph_id not in tables:
        raise ValueError(f"Unknown dev graph: {graph_id}")
    return QATGraphModel(tables[graph_id], **kwargs)


@torch.no_grad()
def calibrate(model: QATGraphModel, batches: Iterable[Tensor]) -> dict[str, float]:
    """Fit every activation scale on ``batches`` (EMA of max-abs) and return the scale table.

    ``update_scales`` is restored afterwards, so the default leaves the scales frozen. For a
    stateful graph the batches are consecutive single frames of one synthetic epoch and the
    P4 state is committed between them.
    """
    model.reset_observers()
    previous, model.update_scales = model.update_scales, True
    state, count = None, 0
    try:
        for index, x in enumerate(batches):
            frame = FrameContext("qat_calibration", index, index * CALIBRATION_FRAME_PERIOD_NS) \
                if model.has_state else None
            result = model.forward_codes(x, state=state, frame=frame)
            state = result.state.commit() if result.state is not None else None
            count += 1
    finally:
        model.update_scales = previous
    if count == 0:
        raise ValueError("QAT_CALIBRATION_EMPTY")
    return model.integer_parameters().scales
