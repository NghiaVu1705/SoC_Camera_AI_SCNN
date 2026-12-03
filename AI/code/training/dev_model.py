"""Trainable FP32 model for the released DEV graphs.

``software.ml.model.GraphModel`` only admits the frozen research bundle (helmet
128 channels at L8-L12). The dev graphs in ``configs/dev/scnn_graphs_v1.json``
(helmet 96 channels) are the topology that the integer backend, the numeric
package and the planned export use, so weights must be trained on them. This
subclass reuses the reviewed node modules and ``forward`` unchanged and only
swaps the identity admission (dev snapshot instead of frozen snapshot).
"""
from __future__ import annotations

from typing import Any

import torch.nn as nn

from software.ml.dev_graphs import dev_graph_snapshot, graph_sha256, load_dev_graph_tables
from software.ml.graphs import FROZEN_GRAPH_SHA256, validate_graph
from software.ml.model import (AlignAddFP32, ConvActivation, FixedMeanFP32, ForwardResult,
                               GraphModel, LearnedP4LIF)

DEV_GRAPH_IDS = ("perception_coarse_dev_v1", "helmet_roi96_dev_v1",
                 "plate_roi128x192_dev_v1", "ocr_line32x160_dev_v1")


class DevGraphModel(GraphModel):
    """FP32 baseline for one dev graph; no BN, same differentiable relaxations."""

    def __init__(self, graph: dict[str, Any]) -> None:
        snapshot = dev_graph_snapshot(graph)
        validate_graph(snapshot)
        nn.Module.__init__(self)
        self.graph = snapshot
        self.graph_id = snapshot["id"]
        self.graph_sha256 = graph_sha256(snapshot)
        self.base_bundle_sha256 = FROZEN_GRAPH_SHA256
        self.semantic_task_id = snapshot["semantic_task_id"]
        self.control_id = None
        self.nodes = nn.ModuleDict()
        self.has_state = any(n["op"] == "recurrent_lif" for n in snapshot["layers"])
        for node in snapshot["layers"]:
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

    def forward(self, x, *, state=None, frame=None, zero_spike_ablation: bool = False) -> ForwardResult:
        result = super().forward(x, state=state, frame=frame, zero_spike_ablation=zero_spike_ablation)
        if self.semantic_task_id == "ocr_line32x160":
            result.outputs["ctc_logits_tnc"] = result.outputs["ctc_head"].squeeze(2).permute(2, 0, 1)
        return result


def build_dev_model(graph_id: str) -> DevGraphModel:
    tables = load_dev_graph_tables()
    if graph_id not in tables:
        raise ValueError(f"Unknown dev graph: {graph_id}")
    return DevGraphModel(tables[graph_id])
