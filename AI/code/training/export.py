"""Integer export of a QAT model: backend layers, parity binding and a candidate package.

Nothing here qualifies a numeric package. ``make_integer_model`` reuses the integer
backend's synthetic-binding admission (scope SYNTHETIC_ONLY) as a HOST diagnostic wrapper,
because the trained-parameter binding does not exist in ``software.ml.model`` and that file
may not change. ``write_candidate_package`` writes deterministic bytes (no timestamps, no
pickle): a flat little-endian blob, its JSON index, and a package JSON that says which exported
value fills each VALUE_UNSET record of the release numeric package and which stay unfilled.
"""
from __future__ import annotations

import hashlib
import json
import re
from pathlib import Path
from typing import Any

import numpy as np

from software.ml.dev_graphs import graph_sha256
from software.ml.model import IntegerGraphModel, make_synthetic_parameter_binding
from software.ml.numeric_package import NUMERIC_PACKAGE_BUNDLE_SHA256, load_numeric_packages, package_sha256
from software.training.qat_model import IntegerParameters, QATGraphModel
from software.training.quant import INPUT_SCALE

PACKAGE_SCHEMA = "EITS_SCNN_TRAINED_NUMERIC_PACKAGE_CANDIDATE_1"
INDEX_SCHEMA = "EITS_SCNN_TRAINED_BLOB_INDEX_CANDIDATE_1"
BLOB_FILE, INDEX_FILE, PACKAGE_FILE = "parameters.bin", "parameters_index.json", "package.json"
FIELD_DTYPES = {
    "weights": "i1", "bias": "<i4", "multipliers": "<u4", "shifts": "u1",
    "left_multipliers": "<u4", "left_shifts": "u1", "right_multipliers": "<u4", "right_shifts": "u1",
    "thresholds": "<i2", "current_multipliers": "<u4", "current_shifts": "u1"}
_UNFILLED_REASONS = {
    ("state_lifecycle", "max_gap_ns", "value"):
        "Deployment PTS-gap policy, not a trained parameter; the caller sets it in FrameContext.",
    ("preprocessing", "upstream_crop_or_rectification", "value"):
        "Upstream crop/rectification policy; outside quantisation and training.",
    ("trained_values_status",):
        "Package status flag; only a qualification review may change it, not the exporter.",
}


def _typed(field: str, values: np.ndarray) -> np.ndarray:
    dtype = np.dtype(FIELD_DTYPES[field])
    limits = np.iinfo(dtype)
    if int(values.min()) < limits.min or int(values.max()) > limits.max:
        raise ValueError(f"EXPORT_{field.upper()}_DTYPE_RANGE")
    return np.ascontiguousarray(values.astype(dtype))


def _typed_layers(parameters: IntegerParameters) -> dict[str, dict[str, np.ndarray]]:
    return {name: {field: _typed(field, values) for field, values in fields.items()}
            for name, fields in parameters.layers.items()}


def export_integer_layers(model: QATGraphModel) -> dict[str, dict[str, np.ndarray]]:
    """Layers in the exact dtypes/shapes ``software.ml.model`` admits (i1 OIHW, <i4, <u4, u1, <i2)."""
    return _typed_layers(model.integer_parameters())


def _pack_blob(graph: dict[str, Any], layers: dict[str, dict[str, np.ndarray]]
               ) -> tuple[bytes, list[dict[str, Any]]]:
    chunks, entries, offset = [], [], 0
    for node in graph["layers"]:
        for field, array in sorted(layers.get(node["name"], {}).items()):
            raw = array.tobytes(order="C")
            entries.append({"name": f"{node['name']}.{field}", "layer": node["name"], "field": field,
                            "dtype": array.dtype.str, "shape": list(array.shape), "offset": offset,
                            "nbytes": len(raw), "sha256": hashlib.sha256(raw).hexdigest()})
            chunks.append(raw)
            offset += len(raw)
    return b"".join(chunks), entries


def _fixture_id(blob: bytes) -> str:
    return "TRAINED_EXPORT_PARITY_" + hashlib.sha256(blob).hexdigest()[:16]


def make_integer_model(model: QATGraphModel) -> IntegerGraphModel:
    """Integer backend loaded with the exported layers (HOST diagnostic, SYNTHETIC_ONLY scope)."""
    layers = export_integer_layers(model)
    package = load_numeric_packages()[model.graph_id]
    binding = make_synthetic_parameter_binding(model.graph, package, layers,
                                               fixture_id=_fixture_id(_pack_blob(model.graph, layers)[0]))
    return IntegerGraphModel(model.graph, package, binding)


def _unset_paths(value: Any, path: tuple = ()) -> list[tuple]:
    if value == "VALUE_UNSET" and type(value) is str:
        return [path]
    children = value.items() if isinstance(value, dict) else enumerate(value) if isinstance(value, list) else ()
    return [found for key, child in children for found in _unset_paths(child, path + (key,))]


def _fill_records(graph: dict[str, Any], release: dict[str, Any], parameters: IntegerParameters,
                  blob_names: set[str]) -> tuple[dict[str, Any], list[dict[str, str]]]:
    nodes = {node["name"]: node for node in graph["layers"]}
    scales = parameters.scales
    filled: dict[str, Any] = {}
    unfilled: list[dict[str, str]] = []
    for path in _unset_paths(release):
        key = "/".join(str(part) for part in path)
        if len(path) == 5 and path[0] == "layers" and path[2] == "parameters" and path[4] == "value" \
                and f"{path[1]}.{path[3]}" in blob_names:
            filled[key] = {"blob_entry": f"{path[1]}.{path[3]}"}
        elif len(path) == 4 and path[0] == "layers" and path[2] == "activation_scale":
            filled[key] = {"value": scales[nodes[path[1]]["output"]],
                           "meaning": "real value of one output code (S32 heads: one accumulator step)"}
        elif len(path) == 4 and path[0] == "layers" and path[2] == "state_units_scale":
            filled[key] = {"value": scales[nodes[path[1]]["state"]["id"]],
                           "meaning": "real value of one S16 membrane step"}
        elif len(path) == 4 and path[0] == "heads" and path[2] == "real_scale":
            head = release["heads"][path[1]]
            filled[key] = {"value": [scales[head["id"]]] * head["shape_chw"][0],
                           "meaning": "real value of one S32 accumulator step per channel (one shared unit)"}
        elif path == ("preprocessing", "real_unit_scale", "value"):
            filled[key] = {"value": INPUT_SCALE, "meaning": "real value of one input S8 code (U8 - 128)"}
        else:
            unfilled.append({"path": key, "reason": _UNFILLED_REASONS.get(
                path, "No QAT-produced value is defined for this record.")})
    return filled, unfilled


def _json_bytes(value: Any) -> bytes:
    return (json.dumps(value, sort_keys=True, indent=2, ensure_ascii=True, allow_nan=False) + "\n").encode("ascii")


def write_candidate_package(out_dir: str | Path, model: QATGraphModel,
                            source_checkpoint_sha256: str) -> dict[str, str]:
    """Write blob, index and package JSON into a new or empty directory; return file -> SHA-256."""
    if not re.fullmatch(r"[0-9a-f]{64}", source_checkpoint_sha256):
        raise ValueError("SOURCE_CHECKPOINT_SHA256")
    target = Path(out_dir)
    if target.exists() and (not target.is_dir() or any(target.iterdir())):
        raise FileExistsError(f"Refusing to write into a non-empty path: {target}")
    parameters = model.integer_parameters()
    blob, entries = _pack_blob(model.graph, _typed_layers(parameters))
    blob_sha256 = hashlib.sha256(blob).hexdigest()
    index = _json_bytes({"schema": INDEX_SCHEMA, "blob_file": BLOB_FILE, "blob_bytes": len(blob),
                         "blob_sha256": blob_sha256, "entries": entries})
    release = load_numeric_packages()[model.graph_id]
    filled, unfilled = _fill_records(model.graph, release, parameters, {entry["name"] for entry in entries})
    package = _json_bytes({
        "schema": PACKAGE_SCHEMA, "version": 1, "scope": "CANDIDATE_UNQUALIFIED", "training_authorized": False,
        "graph_id": model.graph_id, "graph_sha256": graph_sha256(model.graph),
        "release_package_id": release["id"], "release_package_sha256": package_sha256(release),
        "release_package_bundle_sha256": NUMERIC_PACKAGE_BUNDLE_SHA256,
        "source_checkpoint_sha256": source_checkpoint_sha256, "parity_fixture_id": _fixture_id(blob),
        "blob": {"file": BLOB_FILE, "bytes": len(blob), "sha256": blob_sha256},
        "index": {"file": INDEX_FILE, "sha256": hashlib.sha256(index).hexdigest()},
        "scales": parameters.scales, "filled_records": filled, "unfilled_records": unfilled,
        "scale_policy": {
            "input": "S8 code = U8 - 128, scale 1/128",
            "activation": "per tensor, EMA of max-abs / 127; spikes 1; upsample and means keep the input scale",
            "weights": "int8 per output channel; raw heads one scale per tensor (shared accumulator unit)",
            "requant": "M/shift = ratio_to_mult_shift(weight_scale * input_scale / output_scale) from master weights",
            "p4": "membrane unit = p4_current code scale; current_to_state identity unless changed"}})
    target.mkdir(parents=True, exist_ok=True)
    files = {BLOB_FILE: blob, INDEX_FILE: index, PACKAGE_FILE: package}
    for name, data in files.items():
        with open(target / name, "xb") as handle:
            handle.write(data)
    return {name: hashlib.sha256(data).hexdigest() for name, data in files.items()}
