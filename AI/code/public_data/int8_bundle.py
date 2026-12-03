r"""Deterministic INT8 deployment bundle of the SCNN dev graphs and an integer executor that reads it (07/11/2026).

Owner request of 07/11/2026 (chat), tasks 2-3: export the INT8 weights (.bin / .hex) with their scale tables and pack
graph JSON, tensors and layer metadata into one bundle that a loader can copy into FPGA / AE350 memory, then check
bit-exactness between the reference software and the hardware model. Plan 7.3 / B11 asks for tensor/state/frame
bit-exactness and a deterministic bundle; B11 stays OPEN (B09 HOLD, no qualified numeric package, quality gates not
met): a bundle written here is ``CANDIDATE_UNQUALIFIED`` development evidence, never a production export.

Layout of ``bundle.bin`` (little-endian, every section starts on a 64-byte boundary, padding bytes are zero):

    header   64 B   magic b"EITSB11\0", u32 version=1, u32 header_bytes=64, u32 section_count,
                    u32 table_offset, u32 table_bytes, u32 total_bytes, then zeros
    table    80 B per section: name (32 B printable ASCII, NUL terminated and NUL padded), u32 offset, u32 nbytes,
                    u32 kind (0 JSON, 1 tensor blob), u32 alignment (64), sha256 of the section bytes (32 B)
    sections per model key K:  "K/graph.json"   canonical JSON of the dev graph (its SHA-256 is the graph digest)
                               "K/index.json"   tensor index (name, layer, field, dtype, shape, offset, nbytes, sha256)
                               "K/params.bin"   tensors in graph layer order, fields sorted, each 16-byte aligned:
                                                weights i1 OIHW (K order cin, kh, kw), bias <i4, multipliers <u4 (U24),
                                                shifts u1 (0..55), ADD left/right multipliers and shifts, LIF
                                                thresholds <i2 (1..32767), current multipliers <u4 and shifts u1
                               "K/meta.json"    scales (real value of one code per tensor id), head decoding
                                                (strides, channel meaning, box encoding), preprocessing, provenance

``bundle.hex`` holds the same bytes as 32-bit little-endian words, one 8-digit lower-case hex word per line
(``$readmemh`` order: line i = bytes 4i..4i+3, byte 4i in the low bits). ``manifest.json`` repeats the table with
SHA-256 of every file.

Determinism (audit fix 07/11/2026; the first version claimed more than the code guaranteed). ``bundle.bin`` and
``bundle.hex`` are a pure function of the dev graph, the parameter tensors and the ``meta`` mapping the caller passes
(scales, decode metadata, preprocessing, hashes of the source weights): the writer reads no clock, host name, path or
dict order and sorts every JSON key, and ``build_bundle`` refuses a ``meta`` that carries an absolute filesystem path, a
wall-clock key (``seconds`` ...) or a key reserved for the writer's identity fields. That guard is a best-effort closed
list (the host path roots and volatile key names of ``is_host_path`` / ``VOLATILE_META_KEYS``), not a proof that a meta
holds no host-dependent value. Two writes of the same models with
the same meta are byte-identical on any host. A stopwatch or a run directory that a caller copies into ``meta`` would
break that, so the writer rejects them; the QAT records keep such values in ``qat_record.json`` and
``quant_public.bundle_entry`` must not copy them. The golden vectors that ``quant_public bundle`` writes beside the
bundle depend in addition on the input rows it is given. ``manifest.json`` also holds the caller's ``provenance``
mapping verbatim (it may name run directories), so its bytes are fixed only for the same provenance; the content
identity of a bundle is the SHA-256 of ``bundle.bin``.

Reading is strict about the layout (audit fix 07/11/2026): for the content it parses, ``read_bundle_bytes`` accepts only
the bytes ``build_bundle`` would lay out, but it does not apply the writer's meta guard, so that bundles written before
the guard (``bundle_b11_v1``, whose meta carries a stopwatch and host paths) stay readable. Names are unique, printable ASCII and NUL terminated;
``kind`` matches the section part; sections follow in the canonical order (graph, index, params, meta per model) with
no gap beyond the 64-byte alignment and no tail; JSON sections are in canonical form; the tensor index lists every
tensor in the documented order with its contract dtype, shape, 16-byte aligned offset and zero padding, and
``blob_bytes`` / ``tensor_align`` agree; ``meta.json`` carries the writer's identity fields (schema, model key, graph
id and digest, scope, lane masks). Any violation, including a malformed JSON or a non-ASCII name, raises
``BundleError`` (never another exception class). ``read_bundle`` also cross-checks ``manifest.json`` (section table,
scope, gates, ``production_export``, file sizes and hashes) against the bytes.

``IntegerExecutor`` runs a graph from the bundle with ``software.ml.integer_ops`` only (the HOST operators that the
18 ``scripts/*_reference.py`` Python reference models of the RTL arithmetic cross-check in ``tests/software``; they
are not an RTL simulation), exactly as ``IntegerGraphModel.forward`` but without its release-package admission, which
exists only for the four v1 graphs. Explicit state in, pending state out: the caller decides commit and cold start.
"""
from __future__ import annotations

from collections import Counter, abc
import hashlib
import json
from pathlib import Path
import re
import struct
from typing import Any, Mapping, Sequence

import numpy as np

from software.ml import integer_ops as ops
from software.ml.dev_graphs import canonical_sha256, dev_graph_snapshot, graph_sha256

MAGIC = b"EITSB11\x00"
VERSION = 1
HEADER_BYTES = 64
ENTRY_BYTES = 80
SECTION_ALIGN = 64
TENSOR_ALIGN = 16
KIND_JSON, KIND_BLOB = 0, 1
BUNDLE_FILE, HEX_FILE, MANIFEST_FILE = "bundle.bin", "bundle.hex", "manifest.json"
MANIFEST_SCHEMA = "EITS_SCNN_INT8_BUNDLE_MANIFEST_1"
META_SCHEMA = "EITS_SCNN_INT8_MODEL_META_1"
INDEX_SCHEMA = "EITS_SCNN_INT8_TENSOR_INDEX_1"
SCOPE = "CANDIDATE_UNQUALIFIED"
GATES = {"B09": "HOLD", "B11": "OPEN"}
FIELD_DTYPES = {
    "weights": "i1", "bias": "<i4", "multipliers": "<u4", "shifts": "u1",
    "left_multipliers": "<u4", "left_shifts": "u1", "right_multipliers": "<u4", "right_shifts": "u1",
    "thresholds": "<i2", "current_multipliers": "<u4", "current_shifts": "u1"}
CONV_OPS = ("conv2d", "conv2d_spike_accumulate")
PARAMETER_OPS = (*CONV_OPS, "add_requant_align", "recurrent_lif")
SECTION_PARTS = ("graph.json", "index.json", "params.bin", "meta.json")
PART_KINDS = {"graph.json": KIND_JSON, "index.json": KIND_JSON, "params.bin": KIND_BLOB, "meta.json": KIND_JSON}
# Keys of meta.json that the writer owns: a caller's meta may neither replace the identity / scope labels nor repeat them.
RESERVED_META_KEYS = frozenset({"schema", "model_key", "graph_id", "graph_sha256", "scope", "lane_masks"})
# Wall-clock values the QAT records carry (calibration stopwatch): they would make the bundle bytes depend on the run.
VOLATILE_META_KEYS = frozenset({"seconds", "elapsed_seconds", "timestamp", "created_at", "datetime", "wall_clock"})
INDEX_KEYS = frozenset({"schema", "graph_id", "graph_sha256", "tensor_align", "blob_bytes", "blob_sha256", "entries"})
_HOST_PATH_AT = re.compile(
    r"""(?:^|[\s=:,;"'(\[{])(?:/(?:Users|home|private|Volumes|tmp|var|opt|mnt|root)/|~[/\\]|[A-Za-z]:[\\/]|\\\\[^\\\s])""")


class BundleError(ValueError):
    """The bundle bytes, an index or a tensor do not satisfy the declared layout."""


def json_bytes(value: Any) -> bytes:
    """Canonical JSON (sorted keys, compact, ASCII): the bytes ``canonical_sha256`` hashes."""
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=True, allow_nan=False).encode("ascii")


def _pad(data: bytes, align: int) -> bytes:
    return data + b"\x00" * (-len(data) % align)


def _align_up(value: int, align: int) -> int:
    return value + (-value % align)


def _sha(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def parameter_specs(node: Mapping[str, Any]) -> dict[str, tuple[tuple[int, ...], str, int, int]]:
    """Field -> (shape, dtype, min, max) of one parameter node, as ``software.ml.model._integer_parameter_layers``."""
    channels = node["output_shape_chw"][0]
    specs: dict[str, tuple[tuple[int, ...], str, int, int]] = {}
    if node["op"] in CONV_OPS:
        specs["weights"] = ((channels, node["input_shape_chw"][0] // node["groups"], *node["kernel_hw"]),
                            FIELD_DTYPES["weights"], -128, 127)
        if node["bias"]:
            specs["bias"] = ((channels,), FIELD_DTYPES["bias"], -2147483648, 2147483647)
        if node["requant"]:
            specs["multipliers"] = ((channels,), FIELD_DTYPES["multipliers"], 0, 16777215)
            specs["shifts"] = ((channels,), FIELD_DTYPES["shifts"], 0, 55)
    elif node["op"] == "add_requant_align":
        for branch in ("left", "right"):
            specs[branch + "_multipliers"] = ((channels,), FIELD_DTYPES[branch + "_multipliers"], 0, 16777215)
            specs[branch + "_shifts"] = ((channels,), FIELD_DTYPES[branch + "_shifts"], 0, 55)
    elif node["op"] == "recurrent_lif":
        specs["thresholds"] = ((channels,), FIELD_DTYPES["thresholds"], 1, 32767)
        specs["current_multipliers"] = ((channels,), FIELD_DTYPES["current_multipliers"], 0, 16777215)
        specs["current_shifts"] = ((channels,), FIELD_DTYPES["current_shifts"], 0, 55)
    return specs


def typed_layers(graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]]) -> dict[str, dict[str, np.ndarray]]:
    """Check the parameter set of every node (fields, shapes, ranges) and return it in the exact contract dtypes."""
    required = {node["name"] for node in graph["layers"] if node["op"] in PARAMETER_OPS}
    if set(layers) != required:
        raise BundleError("PARAMETER_LAYER_SET")
    typed: dict[str, dict[str, np.ndarray]] = {}
    for node in graph["layers"]:
        if node["name"] not in required:
            continue
        specs, values = parameter_specs(node), layers[node["name"]]
        if set(values) != set(specs):
            raise BundleError(node["name"] + "_PARAMETER_FIELDS")
        typed[node["name"]] = {}
        for field, (shape, dtype, lower, upper) in specs.items():
            array = np.asarray(values[field])
            if array.dtype.kind not in "iu" or tuple(array.shape) != shape:
                raise BundleError(f"{node['name']}.{field}_SHAPE_OR_KIND")
            if int(array.min()) < lower or int(array.max()) > upper:
                raise BundleError(f"{node['name']}.{field}_RANGE")
            typed[node["name"]][field] = np.ascontiguousarray(array.astype(np.dtype(dtype)))
    return typed


def pack_parameters(graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]]) -> tuple[bytes, list[dict]]:
    """Tensor blob (graph layer order, fields sorted, 16-byte aligned) and its index entries."""
    typed = typed_layers(graph, layers)
    chunks, entries, offset = [], [], 0
    for node in graph["layers"]:
        for field, array in sorted(typed.get(node["name"], {}).items()):
            raw = array.tobytes(order="C")
            entries.append({"name": f"{node['name']}.{field}", "layer": node["name"], "field": field, "op": node["op"],
                            "dtype": array.dtype.str, "shape": list(array.shape), "offset": offset,
                            "nbytes": len(raw), "sha256": _sha(raw)})
            padded = _pad(raw, TENSOR_ALIGN)
            chunks.append(padded)
            offset += len(padded)
    return b"".join(chunks), entries


def expected_index_entries(graph: Mapping[str, Any]) -> tuple[list[dict[str, Any]], int]:
    """Tensor index entries (every key but ``sha256``) and the blob size that the documented layout dictates for
    ``graph``: graph layer order, fields sorted by name, the contract dtype of ``FIELD_DTYPES``, every tensor on a
    16-byte boundary. Independent of ``pack_parameters``: the reader compares a bundle with this rule, not with the
    writer (audit fix 07/11/2026)."""
    entries, offset = [], 0
    for node in graph["layers"]:
        for field, (shape, dtype, _, _) in sorted(parameter_specs(node).items()):
            dt = np.dtype(dtype)
            nbytes = int(np.prod(shape, dtype=np.int64)) * dt.itemsize
            entries.append({"name": f"{node['name']}.{field}", "layer": node["name"], "field": field, "op": node["op"],
                            "dtype": dt.str, "shape": list(shape), "offset": offset, "nbytes": nbytes})
            offset += nbytes + -nbytes % TENSOR_ALIGN
    return entries, offset


def unpack_parameters(graph: Mapping[str, Any], blob: bytes, entries: Sequence[Mapping[str, Any]]
                      ) -> dict[str, dict[str, np.ndarray]]:
    """Tensors of a ``params.bin`` blob. The index must be exactly the documented layout (``expected_index_entries``:
    order, contract dtype, shape, 16-byte aligned offset, ``nbytes``), every tensor must match its SHA-256, the padding
    bytes must be zero and the blob must end with the last padded tensor (audit fix 07/11/2026: the first version
    followed whatever dtype and offset the index claimed)."""
    expected, size = expected_index_entries(graph)
    if type(entries) is not list or len(entries) != len(expected) or len(blob) != size:
        raise BundleError("INDEX_ENTRIES")
    layers: dict[str, dict[str, np.ndarray]] = {}
    for entry, want in zip(entries, expected):
        name = want["name"]
        if type(entry) is not dict or set(entry) != {*want, "sha256"} or json_bytes({k: entry[k] for k in want}) != json_bytes(want):
            raise BundleError(name + "_INDEX_ENTRY")
        end = want["offset"] + want["nbytes"]
        raw = blob[want["offset"]:end]
        if _sha(raw) != entry["sha256"]:
            raise BundleError(name + "_TENSOR_BYTES")
        if any(blob[end:end + -want["nbytes"] % TENSOR_ALIGN]):
            raise BundleError(name + "_NONZERO_PADDING")
        array = np.frombuffer(raw, dtype=np.dtype(want["dtype"])).reshape(want["shape"]).copy()
        layers.setdefault(want["layer"], {})[want["field"]] = array
    return typed_layers(graph, layers)


def lane_mask_table(graph: Mapping[str, Any]) -> dict[str, list[int]]:
    """12-lane validity masks of every node output (Specification B2.3), for a loader that packs channel groups."""
    return {node["output"]: list(ops.lane_masks(node["output_shape_chw"][0])) for node in graph["layers"]}


# ----------------------------------------------------------------------------------------------- integer executor
class IntegerExecutor:
    """Integer forward of one dev graph from typed layers, with ``software.ml.integer_ops`` only (no torch, no float)."""

    def __init__(self, graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]]) -> None:
        self.graph = dev_graph_snapshot(dict(graph))
        self.graph_id = self.graph["id"]
        self.graph_sha256 = graph_sha256(self.graph)
        self.layers = typed_layers(self.graph, layers)
        self.has_state = any(node["op"] == "recurrent_lif" for node in self.graph["layers"])

    def forward(self, codes: np.ndarray, *, old_state: np.ndarray | None = None, trace: bool = False) -> dict[str, Any]:
        """S8 CHW input -> raw heads (S32 or S8 arrays), pending P4 state (S16) and, with ``trace``, every node output and
        conv accumulator. ``old_state`` None is a cold start (``old = 0``, state not valid), as the integer backend."""
        if type(codes) is not np.ndarray or codes.dtype != np.int8 or tuple(codes.shape) != tuple(self.graph["input"]["shape_chw"]):
            raise BundleError("INPUT_S8_CHW")
        if old_state is not None and not self.has_state:
            raise BundleError("STATELESS_GRAPH")
        values: dict[str, np.ndarray] = {self.graph["input"]["id"]: codes}
        nodes, accumulators = {}, {}
        remaining = Counter(source for node in self.graph["layers"] for source in node["inputs"])
        outputs = {output["id"] for output in self.graph["outputs"]}
        pending, stats = None, {}
        for node in self.graph["layers"]:
            op, name = node["op"], node["name"]
            args = [values[source] for source in node["inputs"]]
            params = self.layers.get(name, {})
            if op in CONV_OPS:
                bias = params["bias"] if node["bias"] else np.zeros(node["output_shape_chw"][0], dtype=np.int32)
                raw = ops.conv2d_s32(args[0], params["weights"], bias, stride_hw=tuple(node["stride_hw"]),
                                     padding_tblr=tuple(node["padding_tblr"]), groups=node["groups"],
                                     activation_kind="S1" if op == "conv2d_spike_accumulate" else "S8")
                if trace:
                    accumulators[node["output"]] = raw
                out = (ops.requant_s8(raw, params["multipliers"], params["shifts"], relu=node["activation"] == "relu")
                       if node["requant"] else raw)
            elif op == "recurrent_lif":
                previous = np.zeros(tuple(node["output_shape_chw"]), dtype=np.int16) if old_state is None else old_state
                pending, out, saturated = ops.lif_current_s8(previous, args[0], params["thresholds"],
                                                             state_valid=old_state is not None,
                                                             multiplier=params["current_multipliers"],
                                                             shift=params["current_shifts"])
                stats = {"spike_count": int(out.sum(dtype=np.int64)), "state_saturated_cells": int(saturated.sum()),
                         "cold_start": old_state is None}
            elif op == "add_requant_align":
                out, _ = ops.add_aligned_s8(args[0], args[1], left_multiplier=params["left_multipliers"],
                                            left_shift=params["left_shifts"], right_multiplier=params["right_multipliers"],
                                            right_shift=params["right_shifts"])
            elif op == "mean_fixed_6x6":
                out = ops.fixed_mean6x6(args[0])
            elif op == "height_mean_fixed2":
                out = ops.height_mean2(args[0])
            elif op == "nearest_upsample2x":
                out = ops.nearest2x_s8(args[0])
            else:
                raise BundleError("OPERATOR_UNSUPPORTED_" + op)
            expected = {1: np.dtype("u1"), 8: np.dtype("i1"), 32: np.dtype("<i4")}[node["output_bits"]]
            if out.shape != tuple(node["output_shape_chw"]) or out.dtype != expected:
                raise BundleError(name + "_OUTPUT_CONTRACT")
            values[node["output"]] = out
            if trace:
                nodes[node["output"]] = out
            for source in node["inputs"]:
                remaining[source] -= 1
                if remaining[source] == 0 and source not in outputs:
                    del values[source]
        if self.has_state and pending is None:
            raise BundleError("P4_UPDATE_MISSING")
        return {"heads": {output["id"]: values[output["id"]] for output in self.graph["outputs"]},
                "state": pending, "nodes": nodes, "accumulators": accumulators, "stats": stats}


# ------------------------------------------------------------------------------------------------ bundle writing
def check_section_key(key: str) -> None:
    """Model key of a section name: 1..20 printable ASCII characters, no space, no '/' (the table name ``key/part`` has
    32 bytes including its NUL)."""
    if not isinstance(key, str) or not 1 <= len(key) <= 20 or "/" in key or not all(0x21 <= ord(c) <= 0x7E for c in key):
        raise BundleError("MODEL_KEY")


def is_host_path(text: str) -> bool:
    """True for a string that is, or embeds at a word start, an absolute filesystem path of a development host. A string
    that starts with '/' (and no blank) is always a path. An embedded path counts after a blank, ``=``, ``:``, ``,``,
    ``;``, a quote, ``(``, ``[`` or ``{`` and only below the roots ``/Users/``, ``/home/``, ``/private/``, ``/Volumes/``,
    ``/tmp/``, ``/var/``, ``/opt/``, ``/mnt/`` and ``/root/`` (best effort: another root, such as ``/etc/``, is not
    recognised in the middle of a text); a drive letter (``C:\\``, ``C:/``), ``~/`` and a UNC prefix count at the same word
    starts. A relative path (``data/tmp/x``, ``./tmp/x``, ``../tmp/x``) is not a host path."""
    return (len(text) > 1 and text[0] == "/" and not text[1].isspace()) or bool(_HOST_PATH_AT.search(text))


def check_meta_values(value: Any, where: str = "meta") -> None:
    """Writer-side guard (audit fix 07/11/2026): ``meta`` is plain JSON data that cannot make the bundle bytes depend on
    the host or the clock. An absolute filesystem path (as a value or a key) raises ``BundleError('META_HOST_PATH ...')``,
    a wall-clock key (``VOLATILE_META_KEYS``) ``META_VOLATILE_KEY``, a non-JSON value ``META_NOT_JSON``; ``where`` names
    the offending place."""
    if isinstance(value, abc.Mapping):
        for key, item in value.items():
            if type(key) is not str:
                raise BundleError(f"META_KEY_TYPE {where}")
            if key.lower() in VOLATILE_META_KEYS:
                raise BundleError(f"META_VOLATILE_KEY {where}.{key}")
            if is_host_path(key):
                raise BundleError(f"META_HOST_PATH {where}.<key>")
            check_meta_values(item, f"{where}.{key}")
    elif isinstance(value, (list, tuple)):
        for number, item in enumerate(value):
            check_meta_values(item, f"{where}[{number}]")
    elif isinstance(value, str):
        if is_host_path(value):
            raise BundleError(f"META_HOST_PATH {where}")
    elif value is not None and not isinstance(value, (bool, int, float)):
        raise BundleError(f"META_NOT_JSON {where}")


def model_sections(key: str, graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]],
                   meta: Mapping[str, Any]) -> list[tuple[str, int, bytes]]:
    """The four sections of one model (see the module docstring). ``meta`` must not repeat a key of
    ``RESERVED_META_KEYS`` (the writer's identity and scope fields) and must pass ``check_meta_values``."""
    check_section_key(key)
    if not isinstance(meta, abc.Mapping):
        raise BundleError("META_TYPE")
    reserved = sorted(RESERVED_META_KEYS.intersection(meta))
    if reserved:
        raise BundleError("META_RESERVED_KEY " + ",".join(reserved))
    check_meta_values(meta)
    snapshot = dev_graph_snapshot(dict(graph))
    graph_raw = json_bytes(snapshot)
    if _sha(graph_raw) != graph_sha256(snapshot):
        raise BundleError("GRAPH_CANONICAL_BYTES")
    blob, entries = pack_parameters(snapshot, layers)
    index = {"schema": INDEX_SCHEMA, "graph_id": snapshot["id"], "graph_sha256": graph_sha256(snapshot),
             "tensor_align": TENSOR_ALIGN, "blob_bytes": len(blob), "blob_sha256": _sha(blob), "entries": entries}
    full_meta = {"schema": META_SCHEMA, "model_key": key, "graph_id": snapshot["id"],
                 "graph_sha256": graph_sha256(snapshot), "scope": SCOPE, "lane_masks": lane_mask_table(snapshot),
                 **meta}
    try:
        meta_raw = json_bytes(full_meta)
    except (TypeError, ValueError) as error:
        raise BundleError("META_NOT_JSON") from error
    return [(f"{key}/graph.json", KIND_JSON, graph_raw), (f"{key}/index.json", KIND_JSON, json_bytes(index)),
            (f"{key}/params.bin", KIND_BLOB, blob), (f"{key}/meta.json", KIND_JSON, meta_raw)]


def build_bundle(models: Sequence[tuple[str, Mapping[str, Any], Mapping[str, Mapping[str, np.ndarray]], Mapping[str, Any]]]
                 ) -> tuple[bytes, list[dict]]:
    """``bundle.bin`` bytes and its table for (key, graph, layers, meta) of every model, in the given order."""
    sections = [section for key, graph, layers, meta in models for section in model_sections(key, graph, layers, meta)]
    names = [name for name, _, _ in sections]
    if len(set(names)) != len(names):
        raise BundleError("DUPLICATE_SECTION")
    for name in names:
        if len(name.encode("ascii")) > 31:
            raise BundleError("SECTION_NAME_TOO_LONG")
    table_offset = HEADER_BYTES
    table_bytes = ENTRY_BYTES * len(sections)
    offset = table_offset + table_bytes
    offset += -offset % SECTION_ALIGN
    body, table = [], []
    for name, kind, data in sections:
        table.append({"name": name, "offset": offset, "nbytes": len(data), "kind": kind, "align": SECTION_ALIGN,
                      "sha256": _sha(data)})
        padded = _pad(data, SECTION_ALIGN)
        body.append(padded)
        offset += len(padded)
    total = offset
    header = MAGIC + struct.pack("<6I", VERSION, HEADER_BYTES, len(sections), table_offset, table_bytes, total)
    header = _pad(header, HEADER_BYTES)
    raw_table = b"".join(name_entry(entry) for entry in table)
    head = header + raw_table
    head = _pad(head, SECTION_ALIGN) if len(head) % SECTION_ALIGN else head
    data = head + b"".join(body)
    if len(data) != total:
        raise BundleError("LAYOUT_SIZE")
    return data, table


def name_entry(entry: Mapping[str, Any]) -> bytes:
    name = entry["name"].encode("ascii")
    return (name + b"\x00" * (32 - len(name)) + struct.pack("<4I", entry["offset"], entry["nbytes"], entry["kind"],
                                                             entry["align"]) + bytes.fromhex(entry["sha256"]))


def hex_words(data: bytes) -> bytes:
    """``$readmemh`` text: one little-endian 32-bit word per line, 8 lower-case hex digits."""
    if len(data) % 4:
        raise BundleError("HEX_WORD_ALIGNMENT")
    words = struct.unpack(f"<{len(data) // 4}I", data)
    return "".join(f"{word:08x}\n" for word in words).encode("ascii")


def manifest_layout() -> dict[str, Any]:
    """The ``layout`` block of ``manifest.json`` (what the writer states and the reader compares)."""
    return {"magic": MAGIC.decode("ascii").rstrip("\x00"), "header_bytes": HEADER_BYTES, "entry_bytes": ENTRY_BYTES,
            "section_align": SECTION_ALIGN, "tensor_align": TENSOR_ALIGN, "endianness": "little",
            "hex": "32-bit little-endian word per line, 8 hex digits ($readmemh)"}


def manifest_bytes(manifest: Mapping[str, Any]) -> bytes:
    """The exact bytes ``write_bundle`` writes for a manifest (sorted keys, indent 1, ASCII, trailing newline)."""
    return (json.dumps(manifest, sort_keys=True, indent=1, ensure_ascii=True, allow_nan=False) + "\n").encode("ascii")


def write_bundle(out_dir: str | Path, models: Sequence[tuple[str, Mapping[str, Any], Mapping[str, Mapping[str, np.ndarray]],
                                                             Mapping[str, Any]]],
                 provenance: Mapping[str, Any]) -> dict[str, str]:
    """Write bundle.bin, bundle.hex and manifest.json into a new or empty directory (never overwrites)."""
    target = Path(out_dir)
    if target.exists() and (not target.is_dir() or any(target.iterdir())):
        raise FileExistsError(f"Refusing to write into a non-empty path: {target}")
    data, table = build_bundle(models)
    text = hex_words(data)
    manifest = {"schema": MANIFEST_SCHEMA, "version": VERSION, "scope": SCOPE, "production_export": False,
                "gates": dict(GATES), "layout": manifest_layout(),
                "files": {BUNDLE_FILE: {"bytes": len(data), "sha256": _sha(data)},
                          HEX_FILE: {"bytes": len(text), "sha256": _sha(text), "words": len(data) // 4}},
                "sections": table, "models": [key for key, _, _, _ in models], "provenance": dict(provenance)}
    raw_manifest = manifest_bytes(manifest)
    target.mkdir(parents=True, exist_ok=True)
    for name, payload in ((BUNDLE_FILE, data), (HEX_FILE, text), (MANIFEST_FILE, raw_manifest)):
        with open(target / name, "xb") as handle:
            handle.write(payload)
    return {BUNDLE_FILE: _sha(data), HEX_FILE: _sha(text), MANIFEST_FILE: _sha(raw_manifest)}


# ------------------------------------------------------------------------------------------------ bundle reading
def _decode_name(raw: bytes) -> str:
    """Section name of one table entry: printable ASCII (0x21..0x7E), NUL terminated, NUL padded to 32 bytes."""
    end = raw.find(b"\x00")
    if end < 1 or any(raw[end:]) or any(not 0x21 <= byte <= 0x7E for byte in raw[:end]):
        raise BundleError("SECTION_NAME")
    return raw[:end].decode("ascii")


def _read_table(data: bytes) -> list[dict[str, Any]]:
    """Header, section table, placement, padding and per-section hashes; the table in file order."""
    if len(data) < HEADER_BYTES or data[:8] != MAGIC:
        raise BundleError("MAGIC")
    version, header_bytes, count, table_offset, table_bytes, total = struct.unpack("<6I", data[8:32])
    if (version != VERSION or header_bytes != HEADER_BYTES or table_offset != HEADER_BYTES
            or table_bytes != ENTRY_BYTES * count or total != len(data) or total % SECTION_ALIGN
            or table_offset + table_bytes > total or any(data[32:HEADER_BYTES])):
        raise BundleError("HEADER")
    table: list[dict[str, Any]] = []
    names: set[str] = set()
    previous_end = table_offset + table_bytes
    for i in range(count):
        raw = data[table_offset + i * ENTRY_BYTES: table_offset + (i + 1) * ENTRY_BYTES]
        name = _decode_name(raw[:32])
        if name in names:
            raise BundleError("DUPLICATE_SECTION")
        names.add(name)
        offset, nbytes, kind, align = struct.unpack("<4I", raw[32:48])
        digest = raw[48:80].hex()
        part = name.rpartition("/")[2]
        if part not in PART_KINDS:
            raise BundleError("SECTION_PART")
        if kind != PART_KINDS[part]:
            raise BundleError("SECTION_KIND")
        if align != SECTION_ALIGN or offset != _align_up(previous_end, SECTION_ALIGN) or offset + nbytes > total:
            raise BundleError("SECTION_PLACEMENT")
        if any(data[previous_end:offset]):
            raise BundleError("NONZERO_PADDING")
        payload = data[offset:offset + nbytes]
        if _sha(payload) != digest:
            raise BundleError(name + "_SHA256")
        table.append({"name": name, "offset": offset, "nbytes": nbytes, "kind": kind, "align": align, "sha256": digest})
        previous_end = offset + nbytes
    if total != _align_up(previous_end, SECTION_ALIGN):
        raise BundleError("TOTAL_BYTES")
    if any(data[previous_end:]):
        raise BundleError("NONZERO_TAIL")
    return table


def _model_keys(table: Sequence[Mapping[str, Any]]) -> list[str]:
    """Model keys in file order; every model must own the four sections consecutively in the canonical order."""
    keys = []
    for start in range(0, len(table), len(SECTION_PARTS)):
        key = table[start]["name"].partition("/")[0]
        try:
            check_section_key(key)
        except BundleError:
            raise BundleError("SECTION_NAME") from None
        if [entry["name"] for entry in table[start:start + len(SECTION_PARTS)]] != [f"{key}/{part}" for part in SECTION_PARTS]:
            raise BundleError(key + "_SECTION_SET")
        keys.append(key)
    return keys


def _load_json(raw: bytes, where: str) -> Any:
    """Parse one JSON section and require that its bytes are the canonical form (``json_bytes``): duplicate keys,
    other spacing, NaN / Infinity, non-ASCII escapes and a float written where the writer writes an integer are refused."""
    def refuse(constant: str) -> Any:
        raise BundleError(where + "_JSON_CONSTANT")
    value = json.loads(raw, parse_constant=refuse)
    if json_bytes(value) != raw:
        raise BundleError(where + "_NOT_CANONICAL")
    return value


def _check_index(key: str, graph: Mapping[str, Any], blob: bytes, index: Any) -> None:
    if type(index) is not dict or set(index) != INDEX_KEYS:
        raise BundleError(key + "_INDEX_KEYS")
    if (index["schema"] != INDEX_SCHEMA or index["graph_id"] != graph["id"] or index["graph_sha256"] != graph_sha256(graph)
            or index["blob_sha256"] != _sha(blob)):
        raise BundleError(key + "_IDENTITY")
    if type(index["tensor_align"]) is not int or index["tensor_align"] != TENSOR_ALIGN:
        raise BundleError(key + "_INDEX_TENSOR_ALIGN")
    if type(index["blob_bytes"]) is not int or index["blob_bytes"] != len(blob):
        raise BundleError(key + "_INDEX_BLOB_BYTES")


def _check_meta(key: str, graph: Mapping[str, Any], meta: Any) -> None:
    """meta.json must carry the writer's identity and scope fields exactly (schema, model key, graph id and digest,
    scope, lane masks); the caller's own keys are free."""
    if type(meta) is not dict:
        raise BundleError(key + "_META_TYPE")
    want = {"schema": META_SCHEMA, "model_key": key, "graph_id": graph["id"], "graph_sha256": graph_sha256(graph),
            "scope": SCOPE, "lane_masks": lane_mask_table(graph)}
    for field, value in want.items():
        if field not in meta or json_bytes(meta[field]) != json_bytes(value):
            raise BundleError(f"{key}_META_{field.upper()}")


def _read_model(key: str, parts: Mapping[str, Mapping[str, Any]]) -> dict[str, Any]:
    # canonical bytes of a registered graph: the section hash is the graph digest (documented), no separate compare
    graph = dev_graph_snapshot(_load_json(parts["graph.json"]["data"], key + "_GRAPH"))
    index = _load_json(parts["index.json"]["data"], key + "_INDEX")
    meta = _load_json(parts["meta.json"]["data"], key + "_META")
    blob = parts["params.bin"]["data"]
    _check_index(key, graph, blob, index)
    _check_meta(key, graph, meta)
    try:
        layers = unpack_parameters(graph, blob, index["entries"])
    except BundleError as error:
        raise BundleError(f"{key}: {error}") from error
    return {"graph": graph, "layers": layers, "meta": meta, "index": index}


def _check_manifest(manifest: Any, table: Sequence[Mapping[str, Any]], result: Mapping[str, Mapping[str, Any]]) -> None:
    """The guard fields and the section table of ``manifest.json`` against the parsed bytes (the file hashes and sizes
    are checked by ``read_bundle``): schema, version, scope, ``production_export``, gates, layout, models, sections."""
    if type(manifest) is not dict:
        raise BundleError("MANIFEST_TYPE")
    want = {"schema": MANIFEST_SCHEMA, "version": VERSION, "scope": SCOPE, "production_export": False,
            "gates": dict(GATES), "layout": manifest_layout(), "models": list(result), "sections": list(table)}
    for field, value in want.items():
        if field not in manifest or json_bytes(manifest[field]) != json_bytes(value):
            raise BundleError("MANIFEST_" + field.upper())
    for key, model in result.items():
        if model["meta"]["scope"] != manifest["scope"]:
            raise BundleError(f"MANIFEST_META_SCOPE {key}")


def _read_bundle(data: bytes, manifest: Any) -> dict[str, Any]:
    table = _read_table(data)
    sections = {entry["name"]: {**entry, "data": data[entry["offset"]:entry["offset"] + entry["nbytes"]]} for entry in table}
    result = {key: _read_model(key, {part: sections[f"{key}/{part}"] for part in SECTION_PARTS})
              for key in _model_keys(table)}
    if manifest is not None:
        _check_manifest(manifest, table, result)
    return result


def read_bundle_bytes(data: bytes, *, manifest: Mapping[str, Any] | None = None) -> dict[str, Any]:
    """Parse and verify a bundle: header, table, section hashes, canonical layout, canonical graph / index / meta JSON,
    the tensor index against the documented layout, tensor hashes and ranges. With ``manifest`` (the parsed
    ``manifest.json``) its section table and guard fields are cross-checked too. Every violation, malformed content
    included, raises ``BundleError`` (audit fix 07/11/2026)."""
    try:
        return _read_bundle(data, manifest)
    except BundleError:
        raise
    except (ValueError, KeyError, TypeError, AttributeError, IndexError, OverflowError, RecursionError,
            struct.error) as error:
        raise BundleError("MALFORMED_" + type(error).__name__) from error


def read_bundle(directory: str | Path) -> dict[str, Any]:
    """Read ``bundle.bin`` of a directory, check it against ``manifest.json`` and ``bundle.hex``, and parse it."""
    directory = Path(directory)
    data = (directory / BUNDLE_FILE).read_bytes()
    text = (directory / HEX_FILE).read_bytes()
    raw_manifest = (directory / MANIFEST_FILE).read_bytes()
    try:
        manifest = json.loads(raw_manifest)
        files = manifest["files"]
        bundle_digest, hex_digest = files[BUNDLE_FILE]["sha256"], files[HEX_FILE]["sha256"]
        schema = manifest.get("schema")
    except (ValueError, KeyError, TypeError, AttributeError) as error:
        raise BundleError("MANIFEST_MALFORMED") from error
    if schema != MANIFEST_SCHEMA or bundle_digest != _sha(data):
        raise BundleError("MANIFEST_BUNDLE_SHA256")
    if hex_digest != _sha(text) or hex_words(data) != text:
        raise BundleError("HEX_DIFFERS_FROM_BIN")
    try:
        canonical = raw_manifest == manifest_bytes(manifest)
        sizes = json_bytes(files) == json_bytes({BUNDLE_FILE: {"bytes": len(data), "sha256": _sha(data)},
                                                  HEX_FILE: {"bytes": len(text), "sha256": _sha(text),
                                                             "words": len(data) // 4}})
    except (TypeError, ValueError) as error:
        raise BundleError("MANIFEST_MALFORMED") from error
    if not canonical:
        raise BundleError("MANIFEST_NOT_CANONICAL")
    if not sizes:
        raise BundleError("MANIFEST_FILES")
    parsed = read_bundle_bytes(data, manifest=manifest)
    if list(parsed) != manifest["models"]:
        raise BundleError("MANIFEST_MODELS")
    return parsed


def _integral_int64(array: Any, side: str) -> np.ndarray:
    values = np.asarray(array)
    if values.dtype.kind in "iub":
        if values.dtype == np.uint64 and values.size and int(values.max()) > np.iinfo(np.int64).max:
            raise BundleError("COMPARE_RANGE_" + side)
        return values.astype(np.int64)
    if values.dtype.kind == "f":
        with np.errstate(invalid="ignore"):                                    # NaN compares False everywhere
            exact = (values >= -(2.0 ** 63)) & (values < 2.0 ** 63) & (values == np.rint(values))
        if not bool(exact.all()):
            raise BundleError("COMPARE_NON_INTEGRAL_" + side)
        return values.astype(np.int64)
    raise BundleError("COMPARE_DTYPE_" + side)


def compare_arrays(left: np.ndarray, right: np.ndarray) -> dict[str, int]:
    """Element mismatches and the largest absolute difference of two integer-valued arrays (int64 compare). An integer
    or bool array is compared as it is; a float array (the float64 trace of a QAT model) must hold finite integral
    values inside the int64 range: a fractional, NaN, infinite or out-of-range value raises
    ``BundleError('COMPARE_NON_INTEGRAL_left' / '_right')`` instead of being truncated into agreement (audit fix
    07/11/2026). A shape mismatch raises ``COMPARE_SHAPE``, any other dtype ``COMPARE_DTYPE_<side>``."""
    a_raw, b_raw = np.asarray(left), np.asarray(right)
    if a_raw.shape != b_raw.shape:
        raise BundleError("COMPARE_SHAPE")
    a, b = _integral_int64(a_raw, "left"), _integral_int64(b_raw, "right")
    delta = np.abs(a - b)
    return {"elements": int(delta.size), "mismatches": int((delta != 0).sum()), "max_abs_diff": int(delta.max(initial=0))}


__all__ = ["BUNDLE_FILE", "BundleError", "HEX_FILE", "IntegerExecutor", "MANIFEST_FILE", "RESERVED_META_KEYS",
           "VOLATILE_META_KEYS", "build_bundle", "canonical_sha256", "check_meta_values", "check_section_key",
           "compare_arrays", "expected_index_entries", "hex_words", "is_host_path", "json_bytes", "lane_mask_table",
           "manifest_bytes", "manifest_layout", "pack_parameters", "parameter_specs", "read_bundle", "read_bundle_bytes",
           "typed_layers", "unpack_parameters", "write_bundle"]
