"""Load the reviewed R6P2 inference tables without changing their topology."""

from __future__ import annotations

import hashlib
import json
import math
from pathlib import Path
from typing import Any

FROZEN_GRAPH_SHA256 = "b3113a956dcb88a5441b7122f4b63429345c5fd14f6d8f50adb12a4cafedcda7"
GRAPH_IDS = (
    "perception_coarse",
    "perception_shared_helmet_ablation",
    "helmet_roi96",
    "plate_roi128x192",
    "ocr_line32x160",
)
MAIN_GRAPH_IDS = tuple(g for g in GRAPH_IDS if g != "perception_shared_helmet_ablation")
DEFAULT_GRAPH_PATH = Path(__file__).resolve().parents[2] / "configs/research_graphs.json"
ALLOWED_OPS = {
    "conv2d", "conv2d_spike_accumulate", "recurrent_lif",
    "add_requant_align", "nearest_upsample2x",
    "mean_fixed_6x6", "height_mean_fixed2",
}

# Canonical per-graph identities derived from the exact frozen bundle above.
# These are metadata pins, not a second constructor-time file read.
_CANONICAL_GRAPH_DIGESTS = (
    ("perception_coarse", "ba76a35f54c836759f46ec2097f1fa765e5eaa32f0af129cde1c750653a53c67"),
    ("perception_shared_helmet_ablation", "8408431453793567c9287695b80f5ab698019151e78987f6c3f16ef7c147a281"),
    ("helmet_roi96", "2681856c0316a699a61086b7cbb64c7cf1a54981178157d1b0f2d493ca2f858b"),
    ("plate_roi128x192", "72c73a3e6b2d544f07fc8b2f93df0e33d1e3f019ee6e268f6ba461c158752d18"),
    ("ocr_line32x160", "d122c2641d8dacce3eb3f9ea15760daa2b193e49e9f513819e4fc623dc394a5c"),
)


def frozen_graph_snapshot(graph: Any) -> dict[str, Any]:
    """Return an owned exact frozen graph; no files, Torch or caller hooks.

    Accept only native JSON-domain values. Copy before digesting so the
    checked object is the one retained by the model, independent of later
    caller mutation. Concurrent mutation during admission is unsupported;
    the caller must hold exclusive access until this function returns.
    """
    active: set[int] = set()

    def owned(value: Any) -> Any:
        kind = type(value)
        if value is None or kind is str or kind is bool or kind is int:
            return value
        if kind is float:
            if not math.isfinite(value):
                raise ValueError("GRAPH_JSON_NONFINITE")
            return value
        if kind is not list and kind is not dict:
            raise ValueError("GRAPH_JSON_TYPE")
        identity = id(value)
        if identity in active:
            raise ValueError("GRAPH_JSON_CYCLE")
        active.add(identity)
        try:
            if kind is list:
                return [owned(item) for item in value]
            result = {}
            for key, item in value.items():
                if type(key) is not str:
                    raise ValueError("GRAPH_JSON_KEY")
                result[key] = owned(item)
            return result
        finally:
            active.remove(identity)

    try:
        snapshot = owned(graph)
        if type(snapshot) is not dict or type(snapshot.get("id")) is not str:
            raise ValueError("GRAPH_IDENTITY")
        expected = dict(_CANONICAL_GRAPH_DIGESTS).get(snapshot["id"])
        raw = json.dumps(snapshot, sort_keys=True, separators=(",", ":"),
                         ensure_ascii=True, allow_nan=False).encode("utf-8")
        if expected is None or hashlib.sha256(raw).hexdigest() != expected:
            raise ValueError("GRAPH_IDENTITY")
    except RecursionError:
        raise ValueError("GRAPH_JSON_DEPTH") from None
    validate_graph(snapshot)
    return snapshot


def load_graph_tables(path: str | Path = DEFAULT_GRAPH_PATH) -> dict[str, dict[str, Any]]:
    raw = Path(path).read_bytes()
    digest = hashlib.sha256(raw).hexdigest()
    if digest != FROZEN_GRAPH_SHA256:
        raise ValueError(f"Graph identity changed: {digest}; review before building")
    bundle = json.loads(raw)
    if bundle["revision"] != "R6-ANALYTIC-P2":
        raise ValueError("Expected the reviewed R6-ANALYTIC-P2 revision")
    graphs = {graph["id"]: graph for graph in bundle["graphs"]}
    if set(graphs) != set(GRAPH_IDS):
        raise ValueError("Frozen graph IDs differ")
    for graph in graphs.values():
        validate_graph(graph)
    return graphs


def validate_graph(graph: dict[str, Any]) -> None:
    known = {graph["input"]["id"]: graph["input"]["shape_chw"]}
    names: set[str] = set()
    for node in graph["layers"]:
        if node["op"] not in ALLOWED_OPS or node["name"] in names:
            raise ValueError(f"Unsupported or duplicate node: {node['name']}")
        names.add(node["name"])
        if any(source not in known for source in node["inputs"]):
            raise ValueError(f"Non-topological graph at {node['name']}")
        if known[node["inputs"][0]] != node["input_shape_chw"]:
            raise ValueError(f"Input shape mismatch at {node['name']}")
        if node["output"] in known:
            raise ValueError("Duplicate tensor ID")
        if node["op"] in {"conv2d", "conv2d_spike_accumulate"}:
            ci, hi, wi = node["input_shape_chw"]
            co, ho, wo = node["output_shape_chw"]
            kh, kw = node["kernel_hw"]
            sh, sw = node["stride_hw"]
            pt, pb, pl, pr = node["padding_tblr"]
            groups = node["groups"]
            if groups not in (1, ci) or (groups != 1 and co != ci):
                raise ValueError("Only frozen dense or true depthwise groups are allowed")
            expected_hw = ((hi + pt + pb - kh) // sh + 1, (wi + pl + pr - kw) // sw + 1)
            if expected_hw != (ho, wo):
                raise ValueError(f"Output shape mismatch at {node['name']}")
            weights = co * (ci // groups) * kh * kw
            if weights != node["weights_count"] or co != node["bias_count"]:
                raise ValueError(f"Parameter table mismatch at {node['name']}")
            if co * ho * wo * (ci // groups) * kh * kw != node["useful_ops"]:
                raise ValueError(f"Arithmetic table mismatch at {node['name']}")
            if node["activation"] not in {"relu", "none"}:
                raise ValueError("Unexpected activation")
        elif node["op"] == "recurrent_lif":
            if node["output_shape_chw"] != [64, 24, 40] or node["state"]["bits"] != 16:
                raise ValueError("Only the single reviewed P4 state is supported")
        elif node["op"] == "add_requant_align":
            if len(node["inputs"]) != 2 or known[node["inputs"][1]] != node["input_shape_chw"]:
                raise ValueError("ADD inputs must have equal frozen shapes")
        known[node["output"]] = node["output_shape_chw"]
    for output in graph["outputs"]:
        if known.get(output["id"]) != output["shape_chw"]:
            raise ValueError("Raw output table mismatch")
