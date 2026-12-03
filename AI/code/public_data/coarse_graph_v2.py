r"""Direction A coarse detector graph ``perception_coarse_dev_v2`` (owner decision of 03/11/2026).

The frozen R6 graph and ``perception_coarse_dev_v1`` stay unchanged. v2 is a NEW development identity in a NEW pinned
bundle (``configs/dev/scnn_graphs_coarse_v2.json``), registered beside the v1 registry in ``software.ml.dev_graphs``
(``DEV_GRAPH_V2_DIGESTS`` / ``load_dev_graph_tables_v2``). This module is the deterministic generator of that bundle,
the model builder and the training-side helpers; it uses only operators of ``software.ml.graphs.ALLOWED_OPS``, so no
RTL or sealed ``software.ml`` module changes. The integer arithmetic of those operators applies unchanged (QAT against
the integer operators was checked exact node by node on 03/11), but v2 has NO numeric package yet: the project's
integer, export and parity tooling (``software.ml.numeric_package`` and its users) cannot run on v2 until one is made.

Topology (primary variant, 59 nodes, 295,301 parameters, input 3x384x640, every head shape unchanged):

* stem .. ``s4_pw`` as in v1 (stride 16, 128 channels);
* ``N16`` = 2 single-pointwise residual blocks at stride 16 (``s4_context``, ``s4_b1``: DW 3x3 relu, 1x1 none, ADD);
* the v1 P4 hybrid branch (dense projection, ONE ``recurrent_lif`` of shape [64,24,40], spike projection, ADD) on the
  stride-16 trunk, widened from 32 to 64 channels;
* a stride-32 stage: DW 3x3 stride 2, 1x1, then ``N32`` = 5 "sep2" residual blocks (DW 3x3 relu, 1x1 relu, 1x1 none, ADD);
* top-down fusion with the only merge the operator set has (1x1 conv, ``nearest_upsample2x``, ``add_requant_align``):
  stride 32 into the P4 fuse, stride 16 into the stride-8 neck (48 channels), then the unchanged stride-4 rider path;
* ``vehicle_head`` 8x48x80 and ``rider_head`` 13x96x160 raw S32, as in v1.

There is no BatchNorm anywhere, so the residual blocks are initialised near identity for training
(``apply_residual_init``). Hardware is parked: cycles and bytes are HOST ledger arithmetic, not a hardware fit.

Entry points for the other modules: ``build_graph_model(graph_id)`` (any dev graph id, v1 or v2),
``build_coarse_v2_model(for_training=...)`` (a plain ``DevGraphModel``, which ``software.training.loop`` requires) and
``load_partial_state`` (warm start of the tensors whose name and shape match, with a report).

    .venv/bin/python -B -m software.public_data.coarse_graph_v2 --check          # bundle on disk == generator
    .venv/bin/python -B -m software.public_data.coarse_graph_v2 --write          # first generation (never overwrites)
    .venv/bin/python -B -m software.public_data.coarse_graph_v2 --summary        # numbers of the graph
"""
from __future__ import annotations

import argparse
import contextlib
import copy
import json
import math
import sys
from pathlib import Path
from typing import TYPE_CHECKING, Any, Iterable, Mapping

import torch

from software.ml.dev_graphs import (DEFAULT_DEV_GRAPH_PATH, DEV_GRAPH_BUNDLE_SCHEMA, DEV_GRAPH_BUNDLE_SHA256,
                                    DEV_GRAPH_DIGESTS, DEV_GRAPH_SCHEMA, DEV_GRAPH_V2_PATH, ROOT, graph_sha256,
                                    load_dev_graph_tables, load_dev_graph_tables_v2)

if TYPE_CHECKING:
    from software.training.dev_model import DevGraphModel

GRAPH_ID = "perception_coarse_dev_v2"
BASE_GRAPH_ID = "perception_coarse_dev_v1"
TASK = "perception_coarse"
COARSE_GRAPH_IDS = (BASE_GRAPH_ID, GRAPH_ID)       # the graphs a coarse weights file can belong to
RELEASE_ID = "SCNN_COARSE_DIRECTION_A_DEV_V2"
BUNDLE_PATH = DEV_GRAPH_V2_PATH

N16 = 2          # single-pointwise residual blocks at stride 16 (the first one is called s4_context, as in v1)
N32 = 5          # "sep2" residual blocks at stride 32
WIDTH = 128      # trunk width of the new stages; cin <= 128 keeps every dense 1x1 inside the native profile
P4_WIDTH = 64    # P4 hybrid branch (the LIF fixes its input at 64 channels); v1 used 32 for the dense/spike projections
P3_WIDTH = 48    # stride-8 neck; v1 used 32
MAX_LAYERS = 64  # software/ml/physical_schedule.py MAX_LAYERS: a graph above it can never be scheduled
INIT_SEED = 20261103        # seed of the initial weights of a v2 training run (train_public)
RESIDUAL_INIT_SCALE = 0.1   # see apply_residual_init


# ----------------------------------------------------------------------------------------------------------------
# graph generator
# ----------------------------------------------------------------------------------------------------------------
class GraphBuilder:
    """Appends nodes with exactly the field set and key order of ``configs/dev/scnn_graphs_v1.json``.

    Every tensor id equals its node name (as in v1); ids are the append order. Shapes are CHW tuples.
    """

    def __init__(self, input_shape_chw: Iterable[int]) -> None:
        self.layers: list[dict[str, Any]] = []
        self.shapes: dict[str, tuple[int, int, int]] = {"input": tuple(input_shape_chw)}

    def _append(self, node: dict[str, Any], out_shape: tuple[int, int, int]) -> str:
        name = node["name"]
        if name in self.shapes:
            raise ValueError(f"duplicate tensor id {name}")
        self.layers.append(node)
        self.shapes[name] = tuple(out_shape)
        return name

    def conv(self, name: str, src: str, cout: int, *, kernel: int = 1, stride: int = 1, groups: int = 1,
             activation: str = "relu", op: str = "conv2d", raw: bool = False) -> str:
        """Dense or depthwise convolution; ``raw`` is a head (S32 output, no requantisation)."""
        cin, hin, win = self.shapes[src]
        pad = (kernel - 1) // 2
        hout, wout = (hin + 2 * pad - kernel) // stride + 1, (win + 2 * pad - kernel) // stride + 1
        weights, terms = cout * (cin // groups) * kernel * kernel, (cin // groups) * kernel * kernel
        node = {"id": len(self.layers), "name": name, "op": op, "inputs": [src], "output": name,
                "input_shape_chw": [cin, hin, win], "output_shape_chw": [cout, hout, wout],
                "kernel_hw": [kernel, kernel], "stride_hw": [stride, stride], "padding_tblr": [pad, pad, pad, pad],
                "groups": groups, "weight_bits": 8, "activation_bits": 1 if op == "conv2d_spike_accumulate" else 8,
                "accumulator_bits": 32, "output_bits": 32 if raw else 8, "activation": activation, "bias": True,
                "requant": not raw, "weight_layout": "OIHW", "weights_count": weights, "bias_count": cout,
                "terms_per_output": terms, "useful_ops": weights * hout * wout}
        return self._append(node, (cout, hout, wout))

    def depthwise(self, name: str, src: str, *, stride: int = 1, activation: str = "relu") -> str:
        channels = self.shapes[src][0]
        return self.conv(name, src, channels, kernel=3, stride=stride, groups=channels, activation=activation)

    def add(self, name: str, left: str, right: str) -> str:
        shape = self.shapes[left]
        if self.shapes[right] != shape:
            raise ValueError(f"ADD {name}: {left} {shape} and {right} {self.shapes[right]} differ")
        node = {"id": len(self.layers), "name": name, "op": "add_requant_align", "inputs": [left, right],
                "output": name, "input_shape_chw": list(shape), "output_shape_chw": list(shape), "output_bits": 8,
                "non_MAC_output_elements": math.prod(shape)}
        return self._append(node, shape)

    def upsample2x(self, name: str, src: str) -> str:
        c, h, w = self.shapes[src]
        node = {"id": len(self.layers), "name": name, "op": "nearest_upsample2x", "inputs": [src], "output": name,
                "input_shape_chw": [c, h, w], "output_shape_chw": [c, 2 * h, 2 * w], "output_bits": 8,
                "non_MAC_output_elements": c * 2 * h * 2 * w}
        return self._append(node, (c, 2 * h, 2 * w))

    def adopt(self, node: Mapping[str, Any]) -> str:
        """Append a copy of an existing node (the v1 LIF) under the next id; its input must have the declared shape."""
        node = copy.deepcopy(dict(node))
        node["id"] = len(self.layers)
        if self.shapes[node["inputs"][0]] != tuple(node["input_shape_chw"]):
            raise ValueError(f"{node['name']}: input shape differs from {node['inputs'][0]}")
        return self._append(node, tuple(node["output_shape_chw"]))

    def residual_block(self, prefix: str, src: str, *, separable_pair: bool) -> str:
        """DW 3x3 relu -> [1x1 relu ->] 1x1 none -> ADD(src, branch). ``separable_pair`` adds the inner 1x1 (sep2)."""
        channels = self.shapes[src][0]
        branch = self.depthwise(prefix + "_dw", src)
        if separable_pair:
            branch = self.conv(prefix + "_pw1", branch, channels)
        branch = self.conv(prefix + ("_pw2" if separable_pair else "_pw"), branch, channels, activation="none")
        return self.add(prefix + "_add", src, branch)


def _topology_note(n16: int, n32: int) -> str:
    return (f"Direction A (owner decision 03/11/2026) on perception_coarse_dev_v1: {n16} stride-16 single-1x1 residual "
            f"blocks, a stride-32 stage (DW s2, 1x1, {n32} DW-1x1-1x1 residual blocks), top-down 1x1 + nearest2x + "
            f"add_requant_align fusion s32->s16->s8, P4 dense/spike projections 32->{P4_WIDTH} channels (the single LIF "
            f"[64,24,40] is unchanged), s8 neck 32->{P3_WIDTH}; head names, head shapes and the rider path unchanged")


def build_coarse_v2_graph(n16: int = N16, n32: int = N32, *, graph_id: str | None = None) -> dict[str, Any]:
    """The graph dict (deterministic; no file is written). ``n16``/``n32`` are exploration knobs: only the primary
    variant may carry the pinned id, any other needs an explicit ``graph_id`` and is never registered."""
    if n16 < 1 or n32 < 1:
        raise ValueError("n16 and n32 must be at least 1")
    if graph_id == GRAPH_ID and (n16, n32) != (N16, N32):
        raise ValueError(f"only the primary variant ({N16}, {N32}) may carry the pinned id {GRAPH_ID}")
    if graph_id is None:
        if (n16, n32) != (N16, N32):
            raise ValueError(f"variant ({n16}, {n32}) is not the pinned primary; pass an explicit graph_id")
        graph_id = GRAPH_ID
    base = load_dev_graph_tables()[BASE_GRAPH_ID]
    lif = next(node for node in base["layers"] if node["op"] == "recurrent_lif")
    b = GraphBuilder(base["input"]["shape_chw"])
    # A. stem .. s4_pw exactly as v1 (stride 16, 128 channels)
    b.conv("stem", "input", 24, kernel=3, stride=2)
    b.depthwise("s2_dw", "stem", stride=2)
    b.conv("s2_pw", "s2_dw", 48)
    b.depthwise("s3_dw", "s2_pw", stride=2)
    b.conv("s3_pw", "s3_dw", 96)
    b.depthwise("s4_dw", "s3_pw", stride=2)
    trunk = b.conv("s4_pw", "s4_dw", WIDTH)
    # B. stride-16 residual blocks (the first keeps the v1 name s4_context)
    for k in range(n16):
        trunk = b.residual_block("s4_context" if k == 0 else f"s4_b{k}", trunk, separable_pair=False)
    # C. P4 hybrid branch on the stride-16 trunk; the LIF keeps its 64-channel input and its state
    b.conv("p4_dense_proj", trunk, P4_WIDTH)
    b.conv("p4_current", trunk, 64, activation="none")
    b.adopt(lif)
    b.conv("p4_spike_proj", "p4_lif", P4_WIDTH, op="conv2d_spike_accumulate", activation="none")
    fuse = b.add("p4_temporal_fuse", "p4_dense_proj", "p4_spike_proj")
    # D. stride-32 stage
    b.depthwise("s5_dw", trunk, stride=2)
    deep = b.conv("s5_pw", "s5_dw", WIDTH)
    for k in range(1, n32 + 1):
        deep = b.residual_block(f"s5_b{k}", deep, separable_pair=True)
    # E. top-down fusion s32 -> s16 -> s8
    b.conv("p5_lateral", deep, P4_WIDTH, activation="none")
    b.upsample2x("p5_up", "p5_lateral")
    b.add("p4_merge", fuse, "p5_up")
    b.depthwise("p4_refine_dw", "p4_merge")
    b.conv("p4_refine_pw", "p4_refine_dw", P4_WIDTH)
    b.conv("p4_to_p3", "p4_refine_pw", P3_WIDTH, activation="none")
    b.upsample2x("p4_up", "p4_to_p3")
    b.conv("p3_lateral", "s3_pw", P3_WIDTH)
    b.add("p3_add", "p3_lateral", "p4_up")
    b.depthwise("p3_refine_dw", "p3_add")
    b.conv("p3_refine_pw", "p3_refine_dw", P3_WIDTH)
    # F. vehicle head, stride 8
    b.conv("vehicle_head", "p3_refine_pw", 8, activation="none", raw=True)
    # G. stride-4 rider path exactly as v1
    b.conv("p2_lateral", "s2_pw", 32)
    b.conv("p3_to_p2", "p3_refine_pw", 32)
    b.upsample2x("p3_up", "p3_to_p2")
    b.add("p2_add", "p2_lateral", "p3_up")
    b.depthwise("p2_refine_dw", "p2_add")
    b.conv("p2_refine_pw", "p2_refine_dw", 32)
    b.conv("rider_head", "p2_refine_pw", 13, activation="none", raw=True)
    return {"schema": DEV_GRAPH_SCHEMA, "version": 2, "id": graph_id, "semantic_task_id": base["semantic_task_id"],
            "scope": base["scope"], "source_graph_bundle": copy.deepcopy(base["source_graph_bundle"]),
            "input": copy.deepcopy(base["input"]), "layers": b.layers, "outputs": copy.deepcopy(base["outputs"]),
            "state_only": copy.deepcopy(base["state_only"]),
            "derived_from": {"id": BASE_GRAPH_ID, "graph_sha256": DEV_GRAPH_DIGESTS[BASE_GRAPH_ID],
                             "bundle": {"path": str(DEFAULT_DEV_GRAPH_PATH.relative_to(ROOT)),
                                        "sha256": DEV_GRAPH_BUNDLE_SHA256}},
            "topology_change": _topology_note(n16, n32)}


def build_coarse_v2_bundle(graph: dict[str, Any] | None = None) -> dict[str, Any]:
    graph = build_coarse_v2_graph() if graph is None else graph
    return {"schema": DEV_GRAPH_BUNDLE_SCHEMA, "version": 2, "release_id": RELEASE_ID, "scope": graph["scope"],
            "training_authorized": False, "hardware_execution_authorized": False, "graphs": [graph]}


def render_bundle(bundle: Mapping[str, Any]) -> bytes:
    """The bytes of the bundle file: the v1 convention (``json.dumps(indent=2)`` plus one newline)."""
    return (json.dumps(bundle, indent=2) + "\n").encode("utf-8")


def expected_bundle_bytes() -> bytes:
    return render_bundle(build_coarse_v2_bundle())


# ----------------------------------------------------------------------------------------------------------------
# metadata helpers (pure Python over the graph dict)
# ----------------------------------------------------------------------------------------------------------------
_CONV_OPS = ("conv2d", "conv2d_spike_accumulate")


def parameter_count(graph: Mapping[str, Any]) -> int:
    """Trainable scalars of the FP32 model: conv weights and biases plus the 64 learned LIF thresholds."""
    total = 0
    for node in graph["layers"]:
        if node["op"] in _CONV_OPS:
            total += node["weights_count"] + node["bias_count"]
        elif node["op"] == "recurrent_lif":
            total += node["output_shape_chw"][0]
    return total


def ideal_cycles(graph: Mapping[str, Any], pe: int = 12, simd: int = 16) -> int:
    """MAC issue slots of the frozen PE12 x SIMD16 layout (the service-budget ledger's rule, recounted here)."""
    total = 0
    for node in graph["layers"]:
        if node["op"] not in _CONV_OPS:
            continue
        cin, cout = node["input_shape_chw"][0], node["output_shape_chw"][0]
        groups, (ho, wo) = node["groups"], node["output_shape_chw"][1:]
        terms = cin // groups * node["kernel_hw"][0] * node["kernel_hw"][1]
        blocks = -(-cout // pe) if groups == cin == cout else groups * -(-(cout // groups) // pe)
        total += blocks * -(-terms // simd) * ho * wo
    return total


def receptive_field(graph: Mapping[str, Any], output: str = "vehicle_head", axis: int = 0,
                    cells: Iterable[int] = range(256)) -> tuple[int, int]:
    """(min, max) input pixels one cell of ``output`` depends on, along ``axis`` (0 = height, 1 = width).

    The dependency interval of the cell is propagated backward through the DAG without border clipping:
    conv ``[a*s-p, b*s-p+k-1]``, nearest upsample ``[a//2, b//2]``, ADD the union of both inputs, LIF the identity
    (a per-cell update). The extent depends on the alignment of the cell with the upsampling grids, hence a range.
    """
    layers = list(graph["layers"])
    producer = {node["output"]: node for node in layers}
    if output not in producer:
        raise ValueError(f"unknown output {output}")
    extents = []
    for cell in cells:
        need: dict[str, tuple[int, int]] = {output: (cell, cell)}
        for node in reversed(layers):
            if node["output"] not in need:
                continue
            lo, hi = need[node["output"]]
            op = node["op"]
            if op in _CONV_OPS:
                k, s, p = node["kernel_hw"][axis], node["stride_hw"][axis], node["padding_tblr"][2 * axis]
                demand = {node["inputs"][0]: (lo * s - p, hi * s - p + k - 1)}
            elif op == "nearest_upsample2x":
                demand = {node["inputs"][0]: (lo // 2, hi // 2)}
            elif op in ("add_requant_align", "recurrent_lif"):
                demand = {name: (lo, hi) for name in node["inputs"]}
            else:
                raise ValueError(f"receptive field of {op} is not defined here")
            for name, (a, b) in demand.items():
                old = need.get(name)
                need[name] = (a, b) if old is None else (min(old[0], a), max(old[1], b))
        lo, hi = need[graph["input"]["id"]]
        extents.append(hi - lo + 1)
    return min(extents), max(extents)


def residual_branch_nodes(graph: Mapping[str, Any]) -> list[str]:
    """Names of the activation-'none' 1x1 convs that feed a residual ADD (ADDs whose first input is an ancestor of
    the second one: skip connections). FPN merges and the P4 temporal fuse are not skip connections."""
    producer = {node["output"]: node for node in graph["layers"]}

    def ancestors(name: str) -> set[str]:
        seen, stack = set(), [name]
        while stack:
            current = stack.pop()
            if current in seen or current not in producer:
                continue
            seen.add(current)
            stack.extend(producer[current]["inputs"])
        return seen

    found = []
    for node in graph["layers"]:
        if node["op"] == "add_requant_align" and node["inputs"][0] in ancestors(node["inputs"][1]) - {node["inputs"][1]}:
            branch = producer[node["inputs"][1]]
            if branch["op"] != "conv2d" or branch["activation"] != "none" or branch["kernel_hw"] != [1, 1]:
                raise ValueError(f"{node['name']}: residual branch must end in a 1x1 conv without activation")
            found.append(branch["name"])
    return found


def summary(graph: Mapping[str, Any]) -> dict[str, Any]:
    """The numbers recorded in the reports (all recomputed from the graph dict)."""
    from software.hardware.service_budget_v2 import graph_ledger
    ledger = graph_ledger(dict(graph))
    totals = ledger["totals"]
    return {"graph_id": graph["id"], "graph_sha256": graph_sha256(dict(graph)), "nodes": len(graph["layers"]),
            "parameters": parameter_count(graph), "ideal_cycles": ideal_cycles(graph),
            "ledger_ideal_cycles": totals["ideal_issue_cycles"],
            "receptive_field_vehicle_head_px": list(receptive_field(graph, "vehicle_head")),
            "receptive_field_rider_head_px": list(receptive_field(graph, "rider_head")),
            "w8_weight_bytes": totals["w8_weight_bytes"],
            "resident_weight_bias_rq_bytes": totals["resident_weight_bias_rq_bytes"],
            "useful_mac_per_frame": totals["useful_mac_per_frame"],
            "hardware_contract_issues": ledger["hardware_contract_issues"],
            "residual_branch_nodes": residual_branch_nodes(graph)}


# ----------------------------------------------------------------------------------------------------------------
# model builder and training helpers
# ----------------------------------------------------------------------------------------------------------------
def load_graph_v2() -> dict[str, Any]:
    """The pinned v2 graph (admitted through the v2 registry of ``software.ml.dev_graphs``)."""
    return load_dev_graph_tables_v2()[GRAPH_ID]


def apply_residual_init(model: torch.nn.Module, scale: float = RESIDUAL_INIT_SCALE) -> list[str]:
    """Scale down (``scale`` = 0: zero) the weights of every residual-branch 1x1 conv, so each block starts near
    identity. Without BatchNorm, Kaiming-initialised branches add about as much variance as they receive, block after
    block. Measured on smooth random images (03/11/2026): the activation RMS 0.19 at ``s4_pw`` grows to 1.73 at
    ``s5_b5_add`` (9x) and the head outputs start at RMS ~2.2 (v1: 0.3); with scale 0.1 they stay at 0.21 and 0.53.
    Call ONLY when building a model that will be trained, and before any state is loaded: it would overwrite the
    scaled convs' trained weights. Biases are already zero. Returns the names of the convs it changed."""
    if not (math.isfinite(scale) and 0.0 <= scale <= 1.0):
        raise ValueError("residual init scale must lie in [0, 1]")
    names = residual_branch_nodes(model.graph)
    with torch.no_grad():
        for name in names:
            weight = model.nodes[name].conv.weight
            if scale == 0.0:
                weight.zero_()
            else:
                weight.mul_(scale)
    return names


def build_coarse_v2_model(*, for_training: bool = False, seed: int | None = None,
                          residual_scale: float = RESIDUAL_INIT_SCALE) -> DevGraphModel:
    """A plain ``DevGraphModel`` of the pinned v2 graph (``software.training.loop`` refuses subclasses).

    ``for_training`` applies ``apply_residual_init``; leave it off for evaluation and demos that load weights.
    ``seed`` makes the initial weights reproducible and restores the CPU generator state afterwards."""
    from software.training.dev_model import DevGraphModel
    graph = load_graph_v2()
    context = contextlib.nullcontext()
    if seed is not None:
        context = torch.random.fork_rng(devices=[])
    with context:
        if seed is not None:
            torch.default_generator.manual_seed(seed)      # CPU generator only (torch.manual_seed would seed MPS too)
        model = DevGraphModel(graph)
        if for_training:
            apply_residual_init(model, residual_scale)
    return model


def build_graph_model(graph_id: str, *, for_training: bool = False, seed: int | None = None) -> DevGraphModel:
    """Model of any dev graph id: the v1 registry through ``build_dev_model`` (``for_training`` and ``seed`` do not
    apply to it: v1 construction is exactly what it was), v2 through ``build_coarse_v2_model``."""
    if graph_id == GRAPH_ID:
        return build_coarse_v2_model(for_training=for_training, seed=seed)
    from software.training.dev_model import build_dev_model
    return build_dev_model(graph_id)


def read_state(path: str | Path) -> Mapping[str, torch.Tensor]:
    """A state_dict from a weights file or from a checkpoint-style payload with ``model_state`` (as ``load_state``)."""
    payload = torch.load(path, map_location="cpu", weights_only=True)
    return payload.get("model_state", payload) if isinstance(payload, dict) else payload


def load_partial_state(model: torch.nn.Module, source: Mapping[str, torch.Tensor] | str | Path) -> dict[str, Any]:
    """Warm start: copy exactly the tensors of ``source`` (a state_dict or a weights file, e.g. v1 weights) whose name
    AND shape are the model's; nothing else changes.

    Nothing is modified unless at least one tensor matches and every matching tensor is floating point. The returned
    report lists what was loaded, what kept its initialisation and what could not be used, so the run can record it.
    ``partially_loaded_nodes`` names nodes of which only some tensors matched (a conv whose bias has the old shape but
    whose weight has not): their loaded tensors are a warm start of the bias alone."""
    state = source if isinstance(source, Mapping) else read_state(source)
    target = model.state_dict()
    loaded, mismatched, source_only = [], [], []
    for name, value in state.items():
        if name not in target:
            source_only.append(name)
        elif tuple(value.shape) != tuple(target[name].shape):
            mismatched.append({"name": name, "source_shape": list(value.shape), "model_shape": list(target[name].shape)})
        elif not value.dtype.is_floating_point:
            raise ValueError(f"{name}: a warm start needs floating-point tensors, got {value.dtype}")
        else:
            loaded.append(name)
    if not loaded:
        raise ValueError("no tensor of the source matches the model by name and shape")
    with torch.no_grad():
        for name in loaded:
            target[name].copy_(state[name])
    loaded_set = set(loaded)

    def node(name: str) -> str:
        return name.split(".")[1] if name.startswith("nodes.") else name

    loaded_nodes = sorted({node(name) for name in loaded})
    return {"loaded": loaded, "loaded_tensors": len(loaded), "loaded_elements": sum(target[n].numel() for n in loaded),
            "loaded_nodes": loaded_nodes,
            "partially_loaded_nodes": sorted({node(n) for n in target if n not in loaded_set} & set(loaded_nodes)),
            "model_tensors": len(target), "model_elements": sum(t.numel() for t in target.values()),
            "kept_initialisation": [name for name in target if name not in loaded_set],
            "shape_mismatch": mismatched, "source_only": source_only}


# ----------------------------------------------------------------------------------------------------------------
# command line
# ----------------------------------------------------------------------------------------------------------------
def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--check", action="store_true", help="exit 1 unless the bundle file equals the generator output")
    action.add_argument("--write", action="store_true", help="write the bundle if it does not exist (never overwrites)")
    action.add_argument("--summary", action="store_true", help="print the numbers of the generated graph")
    args = parser.parse_args(argv)
    wanted = expected_bundle_bytes()
    if args.summary:
        print(json.dumps(summary(build_coarse_v2_graph()), indent=1, sort_keys=True))
        return 0
    if args.write:
        if BUNDLE_PATH.exists():
            print(f"{BUNDLE_PATH} exists; nothing written", file=sys.stderr)
            return 0 if BUNDLE_PATH.read_bytes() == wanted else 1
        BUNDLE_PATH.write_bytes(wanted)
        print(f"wrote {BUNDLE_PATH} ({len(wanted)} bytes)")
        return 0
    same = BUNDLE_PATH.exists() and BUNDLE_PATH.read_bytes() == wanted
    print("bundle matches the generator" if same else "bundle differs from the generator or is missing")
    return 0 if same else 1


if __name__ == "__main__":
    sys.exit(main())
