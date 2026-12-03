"""Root-run graph/build inspection; machine JSON output, no training/export.

Example from project root:
  python -m software.ml.inspect --output /absolute/reviewed/path/build.json
Add --sanity for synthetic FP32 forwards, one-frame state transitions and a
single backward objective. Synthetic engineering probes are not labels, DV,
quality evaluation, a benchmark, an optimizer step or an integer oracle.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
import platform
import time

import torch

from .graphs import DEFAULT_GRAPH_PATH, FROZEN_GRAPH_SHA256, GRAPH_IDS, load_graph_tables
from .model import ConvActivation, FrameContext, GraphModel, LearnedP4LIF


def inspect_build(model: GraphModel) -> dict:
    rows = []
    total_weights = total_biases = dense_mac = spike_ac = requant_elements = 0
    for node in model.graph["layers"]:
        module = model.nodes[node["name"]]
        row = {"name": node["name"], "op": node["op"],
               "input_shape_chw": node["input_shape_chw"],
               "output_shape_chw": node["output_shape_chw"]}
        if isinstance(module, ConvActivation):
            conv = module.conv
            weight_count, bias_count = conv.weight.numel(), conv.bias.numel()
            if (weight_count, bias_count) != (node["weights_count"], node["bias_count"]):
                raise ValueError("Actual trainable convolution parameter count differs")
            co, ho, wo = node["output_shape_chw"]
            useful = ho * wo * weight_count
            if useful != node["useful_ops"]:
                raise ValueError("Actual convolution arithmetic count differs")
            total_weights += weight_count
            total_biases += bias_count
            if node["op"] == "conv2d_spike_accumulate":
                spike_ac += useful
            else:
                dense_mac += useful
            if node["requant"]:
                requant_elements += co * ho * wo
            row.update({"actual_weight_shape": list(conv.weight.shape),
                        "actual_weights": weight_count, "actual_biases": bias_count,
                        "actual_groups": conv.groups, "useful_ops_including_padding": useful,
                        "issue_counts_from_reviewed_proposal": node["issued_ops_by_layout"],
                        "issue_counts_scope": "proposal arithmetic only; no native cycle/bandwidth measurement"})
        elif isinstance(module, LearnedP4LIF):
            row.update({"actual_learned_threshold_scalars": module.threshold_unconstrained.numel(),
                        "actual_current_scale_buffer_scalars": module.current_to_state.numel(),
                        "one_state_shape_nchw": [1, 64, 24, 40],
                        "native_INT16_logical_state_bytes": 122880,
                        "host_FP32_state_bytes": 245760,
                        "initial_threshold": 2.0, "leak_shift_target": 3})
        rows.append(row)
    learned_thresholds = 64 if model.has_state else 0
    actual_params = sum(parameter.numel() for parameter in model.parameters())
    if actual_params != total_weights + total_biases + learned_thresholds:
        raise ValueError("Unexpected trainable parameters beyond frozen convolutions/64 thresholds")
    return {"graph_id": model.graph_id, "graph_sha256": model.graph_sha256,
            "numeric_status": model.numeric_status, "batch_norm_layers": 0,
            "conv_weights": total_weights, "conv_biases": total_biases,
            "learned_thresholds": learned_thresholds, "actual_training_parameters": actual_params,
            "planned_inference_weights_INT8_bytes": total_weights,
            "planned_inference_bias_INT32_bytes": total_biases * 4,
            "host_FP32_parameter_bytes": actual_params * 4,
            "useful_dense_MAC": dense_mac, "useful_spike_AC": spike_ac,
            "conv_requant_output_elements": requant_elements,
            "layers": rows}


def sanity_forward_backward(model: GraphModel, seed: int) -> dict:
    torch.manual_seed(seed)
    x = torch.randn((1, *model.graph["input"]["shape_chw"]), dtype=torch.float32)
    model.train()
    started = time.perf_counter()
    kwargs = {"frame": FrameContext("synthetic-engineering", 0, 0)} if model.has_state else {}
    result = model(x, **kwargs)
    if any(not torch.isfinite(output).all() for output in result.outputs.values()):
        raise FloatingPointError("Nonfinite FP32 forward")
    # One numerical gradient probe, not supervision or an optimizer/training step.
    objective = sum(output.square().mean() for key, output in result.outputs.items()
                    if key != "ctc_logits_tnc")
    objective.backward()
    gradients = {name: {"finite": bool(torch.isfinite(parameter.grad).all()),
                        "nonzero": bool((parameter.grad != 0).any()),
                        "max_abs": float(parameter.grad.abs().max().item())}
                 for name, parameter in model.named_parameters() if parameter.grad is not None}
    if not gradients or any(not value["finite"] for value in gradients.values()):
        raise FloatingPointError("Missing/nonfinite trainable gradient")
    summary = {"scope": "synthetic host FP32 engineering only; no labels/quality/native timing",
               "output_shapes": {key: list(value.shape) for key, value in result.outputs.items()},
               "state_stats_first": result.state_stats, "gradients": gradients,
               "objective": float(objective.detach().item())}
    if model.has_state:
        assert result.state is not None
        if result.state.valid or not result.state.complete:
            raise RuntimeError("Frame state must remain pending until caller commit")
        with torch.no_grad():
            committed = result.state.commit()
            next_frame = FrameContext("synthetic-engineering", 1, 33333333, max_gap_ns=50000000)
            next_result = model(x, state=committed, frame=next_frame)
            cold_result = model(x, state=committed.invalidate("synthetic_abort"), frame=next_frame)
            zero_result = model(x, state=committed, frame=next_frame, zero_spike_ablation=True)
            if next_result.state_stats["cold_start"] or not cold_result.state_stats["cold_start"]:
                raise RuntimeError("State validity/abort cold-start check failed")
            deltas = {key: float((next_result.outputs[key] - zero_result.outputs[key]).abs().max().item())
                      for key in next_result.outputs}
            summary.update({"state_stats_second": next_result.state_stats,
                            "state_stats_abort": cold_result.state_stats,
                            "hybrid_vs_zero_spike_raw_head_max_delta": deltas,
                            "spike_contribution_observed": any(delta > 0 for delta in deltas.values())})
    summary["host_elapsed_seconds_not_latency_claim"] = time.perf_counter() - started
    model.zero_grad(set_to_none=True)
    return summary


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--graphs", type=Path, default=DEFAULT_GRAPH_PATH)
    parser.add_argument("--graph", action="append", choices=GRAPH_IDS,
                        help="Repeat to select graphs; default all five")
    parser.add_argument("--output", type=Path, required=True)
    parser.add_argument("--sanity", action="store_true")
    parser.add_argument("--seed", type=int, default=1729)
    parser.add_argument("--threads", type=int, default=2)
    args = parser.parse_args()
    if args.threads < 1:
        parser.error("--threads must be positive")
    if args.output.suffix != ".json":
        parser.error("--output must be an explicitly reviewed .json machine-output path")
    torch.set_num_threads(args.threads)
    tables = load_graph_tables(args.graphs)
    package_dir = Path(__file__).resolve().parent
    source_hashes = {path.name: hashlib.sha256(path.read_bytes()).hexdigest()
                     for path in sorted(package_dir.glob("*.py"))}
    report = {"schema": "EITS_NEXT_ML_BUILD_INSPECTION_1", "quality": "UNTRAINED",
              "graph_sha256": FROZEN_GRAPH_SHA256, "source_sha256": source_hashes,
              "host": {"python": platform.python_version(), "torch": torch.__version__,
                       "platform": platform.platform(), "device": "cpu", "threads": args.threads},
              "seed": args.seed, "optimizer_steps": 0, "model_export": False, "graphs": []}
    for graph_id in args.graph or GRAPH_IDS:
        torch.manual_seed(args.seed)
        model = GraphModel(tables[graph_id])
        graph_report = inspect_build(model)
        if args.sanity:
            graph_report["sanity"] = sanity_forward_backward(model, args.seed)
        report["graphs"].append(graph_report)
    # Run evidence is immutable; root chooses a fresh output identity per run.
    with args.output.open("x", encoding="utf-8") as destination:
        destination.write(json.dumps(report, indent=2, allow_nan=False) + "\n")
    print(json.dumps({"output": str(args.output.resolve()), "quality": "UNTRAINED",
                      "graph_count": len(report["graphs"]), "sanity": args.sanity}))


if __name__ == "__main__":
    main()
