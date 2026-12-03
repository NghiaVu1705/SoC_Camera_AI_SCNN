"""Trainable FP32 baseline for the frozen graph, not an integer/export oracle.

Conv/ADD values are real units. Their INT8 scales, RNE requants, fixed-mean
rounding and integer arithmetic-shift LIF require separately reviewed QAT.
The FP32 means and leak are differentiable approximations, deliberately named
in numeric_status. No BN, hidden replay timesteps or extra persistent maps.
"""

from __future__ import annotations

from collections import Counter
from dataclasses import dataclass, replace
from pathlib import Path
from typing import Any
import math

import torch
from torch import Tensor, nn
from torch.nn import functional as F

from .graphs import (DEFAULT_GRAPH_PATH, FROZEN_GRAPH_SHA256, load_graph_tables,
                     frozen_graph_snapshot)


@dataclass(frozen=True)
class FrameContext:
    epoch: str
    frame_id: int
    pts_ns: int
    expected_frame_step: int = 1
    max_gap_ns: int | None = None
    reset_reason: str | None = None

    def __post_init__(self) -> None:
        if not isinstance(self.epoch, str) or any(type(value) is not int for value in
                                                (self.frame_id, self.pts_ns, self.expected_frame_step)):
            raise ValueError("Frame identity/PTS/step require a string epoch and integer values")
        if not self.epoch or self.frame_id < 0 or self.pts_ns < 0 or self.expected_frame_step < 1:
            raise ValueError("Frame identity/PTS/step must be explicit and valid")
        if self.max_gap_ns is not None and (type(self.max_gap_ns) is not int or self.max_gap_ns <= 0):
            raise ValueError("max_gap_ns must be positive")
        if self.reset_reason is not None and (not isinstance(self.reset_reason, str) or not self.reset_reason):
            raise ValueError("An explicit reset reason must be a nonempty string")


@dataclass(frozen=True)
class P4State:
    membrane: Tensor | None = None
    valid: bool = False
    epoch: str | None = None
    frame_id: int | None = None
    pts_ns: int | None = None
    invalid_reason: str = "cold_start"
    complete: bool = False

    def invalidate(self, reason: str) -> P4State:
        """Invalidate the whole logical map; stale memory has no next-frame effect."""
        if not reason:
            raise ValueError("An invalidation reason is required")
        return replace(self, valid=False, complete=False, invalid_reason=reason)

    def commit(self, *, detach: bool = True) -> P4State:
        """Call only after all frame outputs and downstream frame commit succeed."""
        if not self.complete or self.membrane is None:
            raise ValueError("Cannot commit an incomplete frame state")
        membrane = self.membrane.detach() if detach else self.membrane
        return replace(self, membrane=membrane, valid=True, invalid_reason="")


@dataclass(frozen=True)
class ForwardResult:
    outputs: dict[str, Tensor]
    state: P4State | None
    state_stats: dict[str, Any]


class _HardSpike(torch.autograd.Function):
    @staticmethod
    def forward(ctx: Any, voltage_minus_threshold: Tensor) -> Tensor:
        ctx.save_for_backward(voltage_minus_threshold)
        return (voltage_minus_threshold >= 0).to(voltage_minus_threshold.dtype)

    @staticmethod
    def backward(ctx: Any, grad_output: Tensor) -> tuple[Tensor]:
        (distance,) = ctx.saved_tensors
        # Fast-sigmoid surrogate; hard binary forward is unchanged.
        return (grad_output / (1.0 + 5.0 * distance.abs()).square(),)


class LearnedP4LIF(nn.Module):
    def __init__(self) -> None:
        super().__init__()
        # 64 trainable scalars, smooth positive parameterization; initial value 2.
        self.threshold_unconstrained = nn.Parameter(torch.full((64,), math.log(math.expm1(1.0))))
        self.register_buffer("current_to_state", torch.ones(64))
        self.leak_shift = 3

    def effective_threshold(self) -> Tensor:
        return (1.0 + F.softplus(self.threshold_unconstrained)).clamp(max=32767.0)

    def forward(self, current: Tensor, old: Tensor) -> tuple[Tensor, Tensor, Tensor]:
        threshold = self.effective_threshold().view(1, 64, 1, 1)
        # FP32 relaxation: integer C0 uses old - arithmetic_right_shift(old, 3).
        integrated = old - old / (1 << self.leak_shift)
        integrated = integrated + current * self.current_to_state.view(1, 64, 1, 1)
        voltage = integrated.clamp(-32768.0, 32767.0)
        spikes = _HardSpike.apply(voltage - threshold)
        new_state = voltage - spikes * threshold
        return spikes, new_state, integrated


class ConvActivation(nn.Module):
    def __init__(self, node: dict[str, Any]) -> None:
        super().__init__()
        ci = node["input_shape_chw"][0]
        co = node["output_shape_chw"][0]
        pt, pb, pl, pr = node["padding_tblr"]
        if pt != pb or pl != pr:
            raise ValueError("Frozen convolutions require symmetric explicit padding")
        self.conv = nn.Conv2d(ci, co, tuple(node["kernel_hw"]), tuple(node["stride_hw"]),
                              (pt, pl), groups=node["groups"], bias=node["bias"])
        self.activation = node["activation"]
        nn.init.kaiming_normal_(self.conv.weight, mode="fan_in",
                                nonlinearity="relu" if self.activation == "relu" else "linear")
        nn.init.zeros_(self.conv.bias)

    def forward(self, x: Tensor) -> Tensor:
        y = self.conv(x)
        return F.relu(y) if self.activation == "relu" else y


class AlignAddFP32(nn.Module):
    """Both real-valued inputs already use common units in this baseline.

    Future QAT must requant EACH input to output units, add and clamp once;
    C0 forbids a third output rescale. No uncalibrated integer scales here.
    """
    def forward(self, left: Tensor, right: Tensor) -> Tensor:
        return left + right


class FixedMeanFP32(nn.Module):
    def __init__(self, op: str) -> None:
        super().__init__()
        self.op = op

    def forward(self, x: Tensor) -> Tensor:
        if self.op == "mean_fixed_6x6":
            if tuple(x.shape[-2:]) != (6, 6):
                raise ValueError("FIXEDMEAN36 requires exactly 6x6")
            return x.sum(dim=(-2, -1), keepdim=True) / 36.0
        if x.shape[-2] != 2:
            raise ValueError("FIXEDMEAN2 requires exactly two rows")
        return x.sum(dim=-2, keepdim=True) / 2.0


class GraphModel(nn.Module):
    numeric_status = {
        "mode": "FP32_BASELINE_UNTRAINED",
        "conv": "FP32 weight/bias/activations; frozen INT8/INT32 widths are future export targets",
        "add": "two real-unit inputs; no third rescale; future input RNE alignment/clamp uncalibrated",
        "mean": "FP32 division; future nonnegative S8 positive-half-up means NOT implemented",
        "lif": "FP32 state/leak relaxation; hard spikes, learned 64 thresholds; future C1 preclamp requires signed33 integration; no integer equivalence claim",
        "qat": "BLOCKED_PENDING_PREPROCESS_SCALES_NATIVE_OPERATOR_AND_RATE_REVIEW",
        "batch_norm": "absent in both training and inference",
        "quality": "untrained; no F1, sparsity, realtime, power or FPGA fit claim",
    }

    def __init__(self, graph: dict[str, Any] | None, *, control_descriptor=None,
                 control_base_bundle_bytes: bytes | None = None) -> None:
        # PROPOSED: only a rederived owned control graph gets a new identity.
        # This metadata validation precedes Module/parameter construction.
        control_value = None
        if control_descriptor is not None:
            if graph is not None:
                raise ValueError("CONTROL_GRAPH_MUST_COME_FROM_DESCRIPTOR")
            from .scnn_control_graphs import validate_cnn_only_descriptor
            control_value = validate_cnn_only_descriptor(control_base_bundle_bytes, control_descriptor)
            graph = control_value["graph"]
        elif control_base_bundle_bytes is not None:
            raise ValueError("CONTROL_DESCRIPTOR_REQUIRED")
        else:
            # Check and own the exact graph before any Module/parameters.
            # Direct callers need no second bundle/file read.
            graph = frozen_graph_snapshot(graph)
        super().__init__()
        self.graph = graph
        self.graph_id = graph["id"]
        self.graph_sha256 = (control_descriptor.descriptor_sha256 if control_value is not None
                             else FROZEN_GRAPH_SHA256)
        self.base_bundle_sha256 = FROZEN_GRAPH_SHA256
        self.semantic_task_id = (control_value["semantic_task_id"] if control_value is not None else self.graph_id)
        self.control_id = control_value["control_id"] if control_value is not None else None
        self.nodes = nn.ModuleDict()
        self.has_state = any(n["op"] == "recurrent_lif" for n in graph["layers"])
        for node in graph["layers"]:
            op = node["op"]
            if op in {"conv2d", "conv2d_spike_accumulate"}:
                module = ConvActivation(node)
            elif op == "recurrent_lif":
                module = LearnedP4LIF()
            elif op == "add_requant_align":
                module = AlignAddFP32()
            elif op in {"mean_fixed_6x6", "height_mean_fixed2"}:
                module = FixedMeanFP32(op)
            else:
                module = nn.Upsample(scale_factor=2, mode="nearest")
            self.nodes[node["name"]] = module

    def _old_state(self, x: Tensor, state: P4State | None, frame: FrameContext) -> tuple[Tensor, str]:
        reason = frame.reset_reason or ""
        if not reason and (state is None or not state.valid):
            reason = "cold_start" if state is None else state.invalid_reason or "invalid_state"
        if not reason and state is not None:
            if state.epoch != frame.epoch:
                reason = "camera_epoch_changed"
            elif state.frame_id is None or frame.frame_id != state.frame_id + frame.expected_frame_step:
                reason = "missing_or_reordered_frame"
            elif state.pts_ns is None or frame.pts_ns <= state.pts_ns:
                reason = "PTS_discontinuity"
            elif frame.max_gap_ns is not None and frame.pts_ns - state.pts_ns > frame.max_gap_ns:
                reason = "PTS_gap"
        if reason:
            return x.new_zeros((1, 64, 24, 40)), reason
        assert state is not None
        old = state.membrane
        if old is None or tuple(old.shape) != (1, 64, 24, 40) or old.dtype != x.dtype or old.device != x.device:
            raise ValueError("Valid P4 state shape/dtype/device differs from the single frame")
        if not state.complete:
            raise ValueError("Incomplete P4 state cannot be valid")
        if not torch.isfinite(old).all():
            raise ValueError("Nonfinite valid P4 membrane")
        return old, ""

    def forward(self, x: Tensor, *, state: P4State | None = None,
                frame: FrameContext | None = None, zero_spike_ablation: bool = False) -> ForwardResult:
        if self.control_id is not None and (not isinstance(x, Tensor) or x.ndim != 4
                or tuple(x.shape) != (1, 3, 384, 640) or x.dtype != torch.float32):
            raise ValueError("CNN_ONLY_CONTROL_INPUT_SHAPE_DTYPE")
        expected = tuple(self.graph["input"]["shape_chw"])
        if x.ndim != 4 or tuple(x.shape[1:]) != expected or x.dtype != torch.float32:
            raise ValueError(f"Expected FP32 NCHW with CHW={expected}; got {tuple(x.shape)} / {x.dtype}")
        if x.shape[0] < 1 or not torch.isfinite(x).all():
            raise ValueError("Input batch must be nonempty and finite")
        if not self.has_state and (state is not None or frame is not None or zero_spike_ablation):
            raise ValueError("ROI graphs do not update or accept P4 state")
        if self.has_state and (x.shape[0] != 1 or frame is None):
            raise ValueError("Stateful graph requires exactly one camera frame and explicit FrameContext")
        stats: dict[str, Any] = {"numeric_mode": "FP32_BASELINE", "timestep_count": int(self.has_state)}
        pending_state: P4State | None = None
        values = {self.graph["input"]["id"]: x}
        remaining = Counter(source for node in self.graph["layers"] for source in node["inputs"])
        public_ids = {output["id"] for output in self.graph["outputs"]}
        for node in self.graph["layers"]:
            args = [values[source] for source in node["inputs"]]
            module = self.nodes[node["name"]]
            if node["op"] == "recurrent_lif":
                assert frame is not None
                old, reason = self._old_state(x, state, frame)
                spikes, membrane, integrated = module(args[0], old)
                out = torch.zeros_like(spikes) if zero_spike_ablation else spikes
                # Pending state is NOT globally valid until the caller commits the whole frame.
                pending_state = P4State(membrane, False, frame.epoch, frame.frame_id,
                                        frame.pts_ns, "awaiting_frame_commit", True)
                stats.update({
                    "cold_start": bool(reason), "reset_reason": reason,
                    "spike_count": int(spikes.detach().sum().item()),
                    "spike_elements": spikes.numel(),
                    "spike_rate": float(spikes.detach().mean().item()),
                    "state_saturated_cells": int(((integrated.detach() < -32768.0) |
                                                  (integrated.detach() > 32767.0)).sum().item()),
                    "state_min": float(membrane.detach().min().item()),
                    "state_max": float(membrane.detach().max().item()),
                    "state_logical_INT16_bytes": 122880,
                    "host_FP32_state_bytes": membrane.numel() * membrane.element_size(),
                    "threshold_min": float(module.effective_threshold().detach().min().item()),
                    "threshold_max": float(module.effective_threshold().detach().max().item()),
                    "zero_spike_ablation": zero_spike_ablation,
                    "state_commit_required": True,
                })
            else:
                out = module(*args)
            if tuple(out.shape[1:]) != tuple(node["output_shape_chw"]):
                raise RuntimeError(f"Frozen output geometry failed at {node['name']}")
            values[node["output"]] = out
            # Host inference releases fork tensors only after their final consumer.
            # Autograd may retain saved tensors; this is not an FPGA memory measurement.
            for source in node["inputs"]:
                remaining[source] -= 1
                if remaining[source] == 0 and source not in public_ids:
                    del values[source]
        outputs = {output["id"]: values[output["id"]] for output in self.graph["outputs"]}
        if self.graph_id == "ocr_line32x160":
            outputs["ctc_logits_tnc"] = outputs["ctc_head"].squeeze(2).permute(2, 0, 1)
        return ForwardResult(outputs, pending_state, stats)


def build_model(graph_id: str, *, graph_path: str | Path = DEFAULT_GRAPH_PATH) -> GraphModel:
    tables = load_graph_tables(graph_path)
    if graph_id not in tables:
        raise ValueError(f"Unknown frozen graph: {graph_id}")
    return GraphModel(tables[graph_id])


def build_validated_cnn_only_control(base_model, base_bundle_bytes, descriptor,
                                     projection, _validated_from_caller, _plan_from_caller):
    """PROPOSED future ROOT-admitted CPU FP32 factory, never a runtime grant.

    External admission must cover these actual Torch operations and own
    exclusive stable base-model access. Metadata alone cannot prove stable
    weights, an OS/native ABI, or parameter-storage ownership. No optimizer.
    Descriptor/key/shape/dtype faults allocate no candidate Module or weight
    clone. Finite/span validation is actual Torch/native work and can allocate
    temporary Tensors. After construction starts, a failure publishes no
    candidate but may incur allocations; the caller retains real counters.
    """
    from .scnn_control_graphs import (_base, _canonical, _need, BASE_SHA256,
        derive_parameter_projection, validate_cnn_only_descriptor,
        validate_parameter_projection)
    # Never trust caller-supplied validated dictionaries or booleans.
    value = validate_cnn_only_descriptor(base_bundle_bytes, descriptor)
    plan = validate_parameter_projection(base_bundle_bytes, descriptor, projection)
    _need(type(base_model) is GraphModel and base_model.graph_id == "perception_coarse"
          and base_model.graph_sha256 == FROZEN_GRAPH_SHA256 and base_model.has_state is True,
          "BASE_MODEL_IDENTITY")
    _need(_canonical(base_model.graph) == _canonical(_base(base_bundle_bytes, BASE_SHA256)),
          "BASE_MODEL_GRAPH_EXACT")
    _need(type(base_model.training) is bool, "BASE_MODEL_MODE")
    parameter_items = list(base_model.named_parameters(remove_duplicate=False))
    buffer_items = list(base_model.named_buffers(remove_duplicate=False))
    _need(len(parameter_items) == 43 and len(buffer_items) == 1, "BASE_MODEL_FULL_KEYS")
    combined = parameter_items + buffer_items
    _need(len({k for k, _ in combined}) == 44, "BASE_MODEL_DUPLICATE_KEY")
    metadata, tensors, spans = {}, {}, []
    parameter_keys = {k for k, _ in parameter_items}
    for key, tensor in combined:
        _need(isinstance(tensor, Tensor) and tensor.dtype == torch.float32
              and tensor.device.type == "cpu", "BASE_MODEL_CPU_FP32")
        metadata[key] = {"shape": list(tensor.shape), "dtype": "float32",
                         "kind": "parameter" if key in parameter_keys else "buffer"}
        tensors[key] = tensor
    actual_plan = derive_parameter_projection(base_bundle_bytes, descriptor, metadata)
    _need(actual_plan.canonical_bytes == projection.canonical_bytes
          and actual_plan.projection_sha256 == projection.projection_sha256,
          "ACTUAL_BASE_METADATA_MATCH")
    # All44 keys/shapes/dtypes validated before storage/finite checks and
    # before any clone or candidate Module allocation. No GPU query here.
    for key, tensor in combined:
        _need(tensor.is_contiguous() and bool(torch.isfinite(tensor).all()), "BASE_WEIGHT_FINITE_CONTIGUOUS")
        storage = tensor.untyped_storage()
        begin = storage.data_ptr() + tensor.storage_offset() * tensor.element_size()
        end = begin + tensor.numel() * tensor.element_size()
        _need(0 < begin < end <= (1 << 64) - 1 and begin >= storage.data_ptr()
              and end <= storage.data_ptr() + storage.nbytes(), "BASE_STORAGE_SPAN")
        _need(all(end <= lo or hi <= begin for lo, hi in spans), "BASE_STORAGE_ALIAS")
        spans.append((begin, end))
    # Exclusive stable base owner is required through the final clone/copy.
    # fork_rng(devices=[]) preserves CPU RNG around construction; no GPU query.
    with torch.random.fork_rng(devices=[]):
        candidate = GraphModel(None, control_descriptor=descriptor,
                               control_base_bundle_bytes=base_bundle_bytes)
        _need(candidate.has_state is False and candidate.graph_sha256 == descriptor.descriptor_sha256,
              "CANDIDATE_DESCRIPTOR_IDENTITY")
        expected_keys = plan["retained_parameter_keys"]
        actual = dict(candidate.named_parameters(remove_duplicate=False))
        _need(set(actual) == set(expected_keys) and not list(candidate.named_buffers()), "CANDIDATE_KEY_SET")
        _need(all(actual[k].dtype == torch.float32 and actual[k].device.type == "cpu"
                  and list(actual[k].shape) == metadata[k]["shape"] for k in expected_keys),
              "CANDIDATE_CPU_FP32_SHAPES")
        owned = {key: tensors[key].detach().clone() for key in expected_keys}
        candidate.load_state_dict(owned, strict=True)
        for key in expected_keys:
            actual[key].requires_grad_(tensors[key].requires_grad)
            _need(torch.equal(actual[key].detach(), owned[key]), "COMMON_WEIGHT_COPY_EQUALITY")
            lo = actual[key].data_ptr()
            hi = lo + actual[key].numel() * actual[key].element_size()
            _need(all(hi <= begin or end <= lo for begin, end in spans), "CANDIDATE_BASE_ALIAS")
        candidate.train(base_model.training)
    # Caller records frame/source/epoch/profile/time; this model has no P4.
    # semantic_task_id feeds the unchanged 8/13 PartialTaskLoss task namespace.
    return candidate


# The integer backend has its own graph, value binding and lifecycle. Nothing
# above is redirected through quantization or given a different numeric label.
INTEGER_BACKEND_SCHEMA = "EITS_SCNN_INTEGER_BACKEND_1"
SYNTHETIC_PARAMETER_SCHEMA = "EITS_SCNN_SYNTHETIC_PARAMETERS_1"


def _integer_owned_array(value):
    """Immutable, non-aliasing NumPy storage; callers cannot re-enable writes."""
    import numpy as np
    return np.frombuffer(value.tobytes(order="C"), dtype=value.dtype).reshape(value.shape)


def _integer_array(value, shape, dtype, lower, upper, name):
    import numpy as np
    if type(value) is not np.ndarray or value.dtype != np.dtype(dtype):
        raise TypeError(name + "_DTYPE")
    if value.shape != tuple(shape):
        raise ValueError(name + "_SHAPE")
    if value.size == 0 or int(value.min()) < lower or int(value.max()) > upper:
        raise ValueError(name + "_RANGE")
    return _integer_owned_array(value)


def _integer_parameter_layers(graph, layers):
    """Admit every supplied tensor before any forward arithmetic starts."""
    if type(layers) is not dict or any(type(key) is not str for key in layers):
        raise TypeError("INTEGER_PARAMETER_LAYERS_TYPE")
    required = {node["name"] for node in graph["layers"] if node["op"] in
                {"conv2d", "conv2d_spike_accumulate", "add_requant_align", "recurrent_lif"}}
    if set(layers) != required:
        raise ValueError("INTEGER_PARAMETER_LAYER_SET")
    owned = {}
    for node in graph["layers"]:
        name, op = node["name"], node["op"]
        if name not in required:
            continue
        values = layers[name]
        if type(values) is not dict:
            raise TypeError("INTEGER_LAYER_PARAMETERS_TYPE")
        channels = node["output_shape_chw"][0]
        specs = {}
        if op in {"conv2d", "conv2d_spike_accumulate"}:
            shape = (channels, node["input_shape_chw"][0] // node["groups"],
                     *node["kernel_hw"])
            specs["weights"] = (shape, "i1", -128, 127)
            if node["bias"]:
                specs["bias"] = ((channels,), "<i4", -2147483648, 2147483647)
            if node["requant"]:
                specs["multipliers"] = ((channels,), "<u4", 0, 16777215)
                specs["shifts"] = ((channels,), "u1", 0, 55)
        elif op == "add_requant_align":
            for branch in ("left", "right"):
                specs[branch + "_multipliers"] = ((channels,), "<u4", 0, 16777215)
                specs[branch + "_shifts"] = ((channels,), "u1", 0, 55)
        else:
            specs["thresholds"] = ((channels,), "<i2", 1, 32767)
            specs["current_multipliers"] = ((channels,), "<u4", 0, 16777215)
            specs["current_shifts"] = ((channels,), "u1", 0, 55)
        if set(values) != set(specs):
            raise ValueError(name + "_INTEGER_PARAMETER_FIELDS")
        owned[name] = {key: _integer_array(values[key], *spec, name + "." + key)
                       for key, spec in specs.items()}
    return owned


def _integer_parameter_digest(header, layers):
    """Length-delimited metadata and exact little-endian synthetic values."""
    import hashlib
    import json
    digest = hashlib.sha256(b"EITS_SCNN_SYNTHETIC_PARAMETERS_1\n")
    raw = json.dumps(header, sort_keys=True, separators=(",", ":"),
                     allow_nan=False).encode("utf-8")
    digest.update(len(raw).to_bytes(8, "little")); digest.update(raw)
    for name in sorted(layers):
        for key in sorted(layers[name]):
            array = layers[name][key]
            metadata = json.dumps({"layer": name, "parameter": key,
                                   "dtype": array.dtype.str, "shape": list(array.shape)},
                                  sort_keys=True, separators=(",", ":")).encode("utf-8")
            raw = array.tobytes(order="C")
            digest.update(len(metadata).to_bytes(8, "little")); digest.update(metadata)
            digest.update(len(raw).to_bytes(8, "little")); digest.update(raw)
    return digest.hexdigest()


def make_synthetic_parameter_binding(graph, package, layers, *, fixture_id):
    """Bind explicitly supplied test values, never generate/calibrate parameters.

    This scope has no learned real-unit scale mapping. VALUE_UNSET in the release
    package remains unset; M/shift, weights, bias and thresholds here are solely
    declared synthetic integer operands. This is not a trained-model exporter.
    """
    from .dev_graphs import dev_graph_snapshot, graph_sha256
    from .numeric_package import numeric_package_snapshot, package_sha256
    graph = dev_graph_snapshot(graph)
    package = numeric_package_snapshot(package, graph)
    if type(fixture_id) is not str or not fixture_id.strip() or len(fixture_id) > 128:
        raise ValueError("SYNTHETIC_FIXTURE_ID")
    owned = _integer_parameter_layers(graph, layers)
    header = {"schema": SYNTHETIC_PARAMETER_SCHEMA, "scope": "SYNTHETIC_ONLY",
              "fixture_id": fixture_id, "graph_sha256": graph_sha256(graph),
              "package_sha256": package_sha256(package)}
    return {**header, "layers": owned,
            "parameters_sha256": _integer_parameter_digest(header, owned)}


def _integer_parameter_snapshot(graph, package, parameters):
    from .dev_graphs import graph_sha256
    from .numeric_package import package_sha256
    fields = {"schema", "scope", "fixture_id", "graph_sha256", "package_sha256",
              "layers", "parameters_sha256"}
    if type(parameters) is not dict or set(parameters) != fields:
        raise ValueError("INTEGER_PARAMETER_BINDING_FIELDS")
    if any(type(parameters[key]) is not str for key in fields - {"layers"}):
        raise TypeError("INTEGER_PARAMETER_HEADER_TYPE")
    if (parameters["schema"] != SYNTHETIC_PARAMETER_SCHEMA or
            parameters["scope"] != "SYNTHETIC_ONLY" or
            type(parameters["fixture_id"]) is not str or
            not parameters["fixture_id"].strip() or len(parameters["fixture_id"]) > 128):
        raise ValueError("INTEGER_PARAMETER_SCOPE")
    if (parameters["graph_sha256"] != graph_sha256(graph) or
            parameters["package_sha256"] != package_sha256(package)):
        raise ValueError("INTEGER_PARAMETER_IDENTITY")
    owned = _integer_parameter_layers(graph, parameters["layers"])
    header = {key: parameters[key] for key in fields - {"layers", "parameters_sha256"}}
    actual = _integer_parameter_digest(header, owned)
    if type(parameters["parameters_sha256"]) is not str or actual != parameters["parameters_sha256"]:
        raise ValueError("INTEGER_PARAMETER_DIGEST")
    return owned, actual


def _integer_single_owner(method):
    """Reject concurrent/reentrant callers before they can mutate frame state."""
    from functools import wraps

    @wraps(method)
    def owned(self, *args, **kwargs):
        if not self._owner_lock.acquire(blocking=False):
            raise RuntimeError("INTEGER_CONCURRENT_ACCESS")
        try:
            return method(self, *args, **kwargs)
        finally:
            self._owner_lock.release()
    return owned


@dataclass(frozen=True)
class IntegerForwardResult:
    outputs: Any
    intermediates: Any
    raw_accumulators: Any
    pending_state: Any
    state_stats: Any


class IntegerGraphModel:
    """Owned CPU CHW integer execution for a released dev graph and test tuple.

    The FP32 GraphModel is unchanged. No torch operation, float conversion,
    optimizer, fake quantization, decoder or hardware call occurs on this path.
    It owns one P4 map, either committed or pending. Commit requires the exact
    complete result plus the caller's explicit downstream-success declaration;
    a failed/aborted frame has no rollback to an older valid map. A fresh model
    starts cold. As with the finite RTL store, the caller supplies globally
    nonreused camera epochs; this class remembers only the last begun epoch.
    A missing max_gap_ns is explicitly unqualified time-gap policy, never an
    inferred deployment timeout. Frame-order and PTS-monotonicity checks remain.
    All output/trace snapshots are immutable HOST diagnostics,
    not a claim that full tensors reside in the on-chip output store.
    """
    numeric_status = {
        "schema": INTEGER_BACKEND_SCHEMA,
        "mode": "INTEGER_BIT_EXACT_SYNTHETIC_ONLY",
        "trained_model": False,
        "real_unit_scales": "VALUE_UNSET",
        "training_authorized": False,
        "qat": "NOT_IMPLEMENTED_PACKAGE1",
        "placement": "HOLD",
        "hardware_execution": "PARKED",
    }

    def __init__(self, graph, package, parameters):
        from .dev_graphs import dev_graph_snapshot, graph_sha256
        from .numeric_package import numeric_package_snapshot, package_sha256
        self._graph = dev_graph_snapshot(graph)
        self._package = numeric_package_snapshot(package, self._graph)
        self._parameters, self._parameters_sha256 = _integer_parameter_snapshot(
            self._graph, self._package, parameters)
        self._graph_id = self._graph["id"]
        self._graph_sha256 = graph_sha256(self._graph)
        self._package_sha256 = package_sha256(self._package)
        self._has_state = any(n["op"] == "recurrent_lif" for n in self._graph["layers"])
        self._state = None
        self._state_frame = None
        self._valid = False
        self._invalid_reason = "cold_start"
        self._pending_result = None
        self._last_begun = None
        from threading import Lock
        self._owner_lock = Lock()

    @property
    def graph_id(self):
        return self._graph_id

    @property
    def graph_sha256(self):
        return self._graph_sha256

    @property
    def package_sha256(self):
        return self._package_sha256

    @property
    def parameters_sha256(self):
        return self._parameters_sha256

    @property
    def has_state(self):
        return self._has_state

    @property
    def graph(self):
        from .dev_graphs import dev_graph_snapshot
        return dev_graph_snapshot(self._graph)

    @_integer_single_owner
    def state_snapshot(self):
        """Read-only diagnostic copy; it cannot be supplied as committed state."""
        from types import MappingProxyType
        frame = self._state_frame
        return MappingProxyType({"valid": self._valid,
            "membrane": None if self._state is None else _integer_owned_array(self._state),
            "epoch": None if frame is None else frame.epoch,
            "frame_id": None if frame is None else frame.frame_id,
            "pts_ns": None if frame is None else frame.pts_ns,
            "reason": self._invalid_reason, "pending": self._pending_result is not None})

    def _invalidate(self, reason):
        if type(reason) is not str or not reason:
            raise ValueError("INTEGER_ABORT_REASON")
        self._state = None
        self._valid = False
        self._pending_result = None
        self._invalid_reason = reason

    @_integer_single_owner
    def abort(self, reason):
        self._invalidate(reason)

    @_integer_single_owner
    def commit(self, result, *, downstream_committed):
        if type(downstream_committed) is not bool:
            self._invalidate("invalid_commit_declaration")
            raise TypeError("INTEGER_DOWNSTREAM_COMMIT_TYPE")
        if (not self.has_state or self._pending_result is None or
                result is not self._pending_result or self._state is None):
            self._invalidate("invalid_frame_commit")
            raise ValueError("INTEGER_COMPLETE_PENDING_FRAME_REQUIRED")
        if not downstream_committed:
            self._invalidate("downstream_frame_not_committed")
            raise ValueError("INTEGER_DOWNSTREAM_COMMIT_REQUIRED")
        self._valid = True
        self._invalid_reason = ""
        self._pending_result = None

    def _begin_frame(self, frame):
        if type(frame) is not FrameContext:
            raise TypeError("INTEGER_FRAME_CONTEXT_REQUIRED")
        if (frame.expected_frame_step != 1 or frame.frame_id >= 1 << 64 or
                frame.pts_ns >= 1 << 64):
            raise ValueError("INTEGER_CAMERA_FRAME_RANGE_OR_STEP")
        if self._last_begun is not None:
            epoch, frame_id = self._last_begun
            if epoch == frame.epoch and frame.frame_id <= frame_id:
                self._invalidate("missing_or_reordered_frame")
                raise ValueError("INTEGER_FRAME_REPLAY_OR_REORDER")
        reason = frame.reset_reason or ""
        if not reason and not self._valid:
            reason = self._invalid_reason or "invalid_state"
        previous = self._state_frame
        if not reason and previous is not None:
            if frame.epoch != previous.epoch:
                reason = "camera_epoch_changed"
            elif frame.frame_id != previous.frame_id + 1:
                reason = "missing_or_reordered_frame"
            elif frame.pts_ns <= previous.pts_ns:
                reason = "PTS_discontinuity"
            elif frame.max_gap_ns is not None and frame.pts_ns - previous.pts_ns > frame.max_gap_ns:
                reason = "PTS_gap"
        old = self._state if not reason else None
        self._last_begun = (frame.epoch, frame.frame_id)
        # Starting a frame invalidates the former committed map. Only a full
        # successful forward followed by downstream commit can make it valid.
        self._state = None
        self._valid = False
        self._invalid_reason = "frame_incomplete"
        return old, reason

    @_integer_single_owner
    def forward(self, x, *, frame=None, trace=False):
        import numpy as np
        from types import MappingProxyType
        from . import integer_ops as ops
        if type(trace) is not bool:
            if self.has_state:
                self._invalidate("frame_admission_failed")
            raise TypeError("INTEGER_TRACE_TYPE")
        if self._pending_result is not None:
            self._invalidate("previous_frame_not_committed")
            raise ValueError("INTEGER_PENDING_FRAME_REQUIRES_COMMIT_OR_ABORT")
        try:
            # Exact S8 CHW schema; no float/int, batch or layout auto-conversion.
            x = _integer_array(x, self._graph["input"]["shape_chw"], "i1", -128, 127,
                               "INTEGER_INPUT")
            if not self.has_state and frame is not None:
                raise ValueError("INTEGER_STATELESS_FRAME_CONTEXT")
            old, reason = self._begin_frame(frame) if self.has_state else (None, "")
        except BaseException:
            if self.has_state:
                self._invalidate("frame_admission_failed")
            raise
        values = {"input": x}
        intermediates, raw_accumulators = {}, {}
        remaining = Counter(source for n in self._graph["layers"] for source in n["inputs"])
        output_ids = {node["id"] for node in self._graph["outputs"]}
        pending_state = None
        stats = {"numeric_mode": "INTEGER_BIT_EXACT_SYNTHETIC_ONLY",
                 "timestep_count": int(self.has_state), "cold_start": bool(reason),
                 "reset_reason": reason, "state_commit_required": self.has_state,
                 "graph_sha256": self.graph_sha256, "package_sha256": self.package_sha256,
                 "parameters_sha256": self.parameters_sha256, "trained_inference": False,
                 "placement": "HOLD", "hardware_qualified": False}
        if self.has_state:
            stats.update(max_gap_ns=frame.max_gap_ns,
                         time_gap_policy=("VALUE_UNSET" if frame.max_gap_ns is None else "CALLER_EXPLICIT"),
                         epoch_allocator="CALLER_GLOBALLY_NONREUSED_EPOCH_REQUIRED")
        try:
            for node in self._graph["layers"]:
                name, op = node["name"], node["op"]
                args = [values[source] for source in node["inputs"]]
                parameters = self._parameters.get(name, {})
                if op in {"conv2d", "conv2d_spike_accumulate"}:
                    # A graph with bias disabled structurally has a zero addend;
                    # no missing learned bias is silently replaced with zero.
                    bias = parameters["bias"] if node["bias"] else np.zeros(
                        node["output_shape_chw"][0], dtype=np.int32)
                    raw = ops.conv2d_s32(args[0], parameters["weights"], bias,
                        stride_hw=tuple(node["stride_hw"]), padding_tblr=tuple(node["padding_tblr"]),
                        groups=node["groups"],
                        activation_kind="S1" if op == "conv2d_spike_accumulate" else "S8")
                    if trace:
                        raw_accumulators[node["output"]] = _integer_owned_array(raw)
                    out = (ops.requant_s8(raw, parameters["multipliers"], parameters["shifts"],
                                         relu=node["activation"] == "relu")
                           if node["requant"] else raw)
                elif op == "recurrent_lif":
                    previous = np.zeros(tuple(node["output_shape_chw"]), dtype=np.int16) if old is None else old
                    pending_state, out, saturated = ops.lif_current_s8(previous, args[0],
                        parameters["thresholds"], state_valid=old is not None,
                        multiplier=parameters["current_multipliers"], shift=parameters["current_shifts"])
                    pending_state = _integer_owned_array(pending_state)
                    stats.update(spike_count=int(out.sum(dtype=np.int64)),
                                 spike_elements=out.size, state_saturated_cells=int(saturated.sum()),
                                 state_min=int(pending_state.min()), state_max=int(pending_state.max()),
                                 state_semantic_bytes=pending_state.nbytes)
                elif op == "add_requant_align":
                    out, _ = ops.add_aligned_s8(args[0], args[1],
                        left_multiplier=parameters["left_multipliers"], left_shift=parameters["left_shifts"],
                        right_multiplier=parameters["right_multipliers"], right_shift=parameters["right_shifts"])
                elif op == "mean_fixed_6x6":
                    out = ops.fixed_mean6x6(args[0])
                elif op == "height_mean_fixed2":
                    out = ops.height_mean2(args[0])
                elif op == "nearest_upsample2x":
                    out = ops.nearest2x_s8(args[0])
                else:
                    raise ValueError("INTEGER_OPERATOR_UNSUPPORTED")
                expected_dtype = {1: np.dtype("u1"), 8: np.dtype("i1"), 32: np.dtype("<i4")}[node["output_bits"]]
                if out.shape != tuple(node["output_shape_chw"]) or out.dtype != expected_dtype:
                    raise RuntimeError(name + "_INTEGER_OUTPUT_CONTRACT")
                values[node["output"]] = out
                if trace:
                    intermediates[node["output"]] = _integer_owned_array(out)
                for source in node["inputs"]:
                    remaining[source] -= 1
                    if remaining[source] == 0 and source not in output_ids:
                        del values[source]
            outputs = {node["id"]: _integer_owned_array(values[node["id"]])
                       for node in self._graph["outputs"]}
            if self.has_state and pending_state is None:
                raise RuntimeError("INTEGER_P4_UPDATE_MISSING")
            result = IntegerForwardResult(MappingProxyType(outputs), MappingProxyType(intermediates),
                MappingProxyType(raw_accumulators), pending_state, MappingProxyType(stats))
        except BaseException:
            if self.has_state:
                self._invalidate("frame_failed")
            raise
        if self.has_state:
            self._state = pending_state
            self._state_frame = frame
            self._pending_result = result
            self._invalid_reason = "awaiting_frame_commit"
        return result

    __call__ = forward
