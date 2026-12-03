r"""Software handoff package for the HARDWARE session (08/11/2026): layer programs, RTL-oriented weight images, golden
vectors of every node and slice-job traces, generated from the INT8 bundle ``bundle_b11_v2`` (``int8_bundle.py``).

Why. The owner wants the project's SCNN models to run ON THE BOARD (Tang Mega 138K Pro Dock: AE350 RISC-V hard core plus
FPGA fabric), no Mac in the loop. The HARDWARE session will write the RTL; this tool prepares what it needs so that it
does not have to derive the graph, the weight layout, the reduction order or the test vectors itself. Scope is
``CANDIDATE_UNQUALIFIED`` development evidence (``production_export: false``, B09 HOLD, B11 OPEN), never a production
export and never a quality figure.

Honesty rules. Every statement about the hardware carries an evidence id (``EVIDENCE``, E01..E26): ``stated`` = in the
code or docs of the snapshot commit ``HARDWARE_SNAPSHOT_COMMIT`` (file:line), ``inferred`` = read between the lines,
``estimate`` = arithmetic with explicit constants, not a measurement. Nothing here ran on a board. The hardware tree is
NOT read at run time (no git call): the evidence table is a module constant; re-check the cited lines if HEAD moved.

Commands (``python -B -m software.public_data.hw_handoff``)::

    build    --bundle DIR --out DIR [--neural-mhz 50] [--no-acc] [--no-hex] [--no-slice-jobs]
    verify   --package DIR [--bundle DIR] [--shallow]
    hex      --in FILE --width-bits N [--offset B] [--nbytes B] [--out FILE]
    estimate --bundle DIR [--neural-mhz 25|50|67|80|100] [--extra-ahb-cycles N] [--c-mac X] ...

Package contents (all JSON canonical: sorted keys, indent 1, ASCII, trailing newline; no absolute path, no clock, no host
name: ``build`` is a pure function of the bundle bytes, the golden files and this code)::

    README_HANDOFF_VI.md, manifest.json, layer_program_<model>.json, contract/<model>/{graph,index,meta}.json + params.bin
    (byte-exact copies of the bundle sections), weights/ (ROWS192 weight rows, PARAM_G12 bias/M/shift groups, LIF_CFG2944,
    hex dumps, weights_manifest.json), golden/ (input, every node output, accumulators, P4 state, warm chain),
    slice_jobs/ (CSR traces of real jobs of the V0.9 slice with the expected RESULT words).

Conventions. Little-endian; activations CHW; weights OIHW; reduction order (cin_per_group, kh, kw); hex text = one line per
W-bit chunk, lowest-address byte in the last two hex digits (the ``bundle.hex`` rule, W = 32); numpy dtype strings name the
element type (``|i1`` S8 ``.s8``, ``|u1`` spike ``.u8``, ``<i2`` S16 ``.s16``, ``<i4`` S32 ``.s32``).

Python 3.9 compatible; numpy only (the ``software.ml`` package initializer imports torch by itself).
"""
from __future__ import annotations

import argparse
import contextlib
import hashlib
import json
import os
import re
import sys
from pathlib import Path
from typing import Any, Dict, List, Mapping, Optional, Sequence, Tuple

import numpy as np

from software.ml import integer_ops as ops
from software.ml.dev_graphs import graph_sha256
from software.public_data import int8_bundle as ib

# ------------------------------------------------------------------------------------------------------ constants
SCHEMA_MANIFEST = "EITS_HW_HANDOFF_MANIFEST_1"
SCHEMA_LAYER_PROGRAM = "EITS_HW_HANDOFF_LAYER_PROGRAM_1"
SCHEMA_WEIGHTS = "EITS_HW_HANDOFF_WEIGHTS_1"
SCHEMA_GOLDEN = "EITS_HW_HANDOFF_GOLDEN_1"
SCHEMA_CHAIN = "EITS_HW_HANDOFF_WARM_CHAIN_1"
SCHEMA_SLICEJOBS = "EITS_HW_HANDOFF_SLICEJOBS_1"
SCHEMA_SLICEJOB_TEXT = "EITS_HW_HANDOFF_SLICEJOB_1"
VERSION = 1
SCOPE = ib.SCOPE
GATES = dict(ib.GATES)
GENERATOR = {"module": "software.public_data.hw_handoff", "schema_version": 1}
HARDWARE_SNAPSHOT_COMMIT = "5ae8e7086199d0ab5f756425204f4cd77f942d45"   # HEAD read in the second pass (08/11): the MPW lines cited
#   by Q13 (RESULTS_V0.md:66, BRINGUP.md:18) exist only from this commit; every other cited file is byte-identical to a5ddeec2
README_NAME = "README_HANDOFF_VI.md"
MANIFEST_NAME = "manifest.json"
CASES = ("case00", "case01")
CONV_OPS = ib.CONV_OPS

LANES = 12                      # PE count of the frozen array = output lanes of one group
SIMD = 16                       # elements of one reduction block
ROW_BYTES = LANES * SIMD        # 192: one weight-bank row = 16 S8 weights for each of 12 PEs
SLICE_MAX_PIX = 8               # V0.9 slice: pixels per job (ENGINE_CSR_V0.md:37)
SLICE_MAX_BLOCKS = 4            # V0.9 slice: 16-element blocks per job (ENGINE_CSR_V0.md:40)
ENGINE_BASE = 0xE8000000
OFF_CTRL, OFF_STATUS, OFF_IRQ_STATUS, OFF_JOB_SUBMIT, OFF_ST_CFG = 0x004, 0x008, 0x00C, 0x014, 0x040
OFF_BIAS, OFF_RQ_M, OFF_RQ_SH, OFF_SRC, OFF_WEIGHT, OFF_RESULT = 0x100, 0x140, 0x180, 0x200, 0x400, 0x800
RESULT_PIXEL_STRIDE = 0x80
LIF_CHANNELS, LIF_FIELD_BITS = 64, 46
LIF_CFG_BYTES = LIF_CHANNELS * LIF_FIELD_BITS // 8            # 368 B = 2944 bit
LIF_THRESHOLD_MAX, LIF_SHIFT_MAX = 32767, 55                  # the RTL refuses more (eits_lif_serial_join.v:287-289)
S32_BITS = 32                                                 # accumulator width (E04); see merge_case_stats
HEX_WIDTHS = (32, 256)

ROLES = ("readme", "manifest", "layer_program", "contract", "weights_rows192", "weights_params_g12", "weights_lif_cfg",
         "weights_hex32", "weights_hex256", "weights_hex2944", "weights_manifest", "golden_input", "golden_node",
         "golden_acc", "golden_state", "golden_manifest", "slice_job", "slice_jobs_manifest")
CERTAINTY = ("stated", "inferred", "estimate")
STATUSES = ("native", "native_needs_repack", "outside_schema", "no_rtl", "no_frontend", "unlinked")
MODES = ("dense_job", "dense_job_split_k", "dense_job_raw_acc", "cpu_depthwise", "cpu_add_requant", "cpu_lif",
         "cpu_upsample", "cpu_mean")
FULL_UNITS = ("engine_conv", "engine_lif", "engine_add", "cpu_or_new_rtl")
FULL_KINDS = ("STEM", "DW", "DENSE", "DENSE_S1", "OCR", "ADD", "LIF", "UPSAMPLE", "MEAN36", "MEAN2")
NODE_OPS = (*CONV_OPS, "add_requant_align", "recurrent_lif", "nearest_upsample2x", "mean_fixed_6x6", "height_mean_fixed2")
NODE_CLASSES = ("stem_3x3", "depthwise_3x3", "pointwise_1x1", "head_1x1_raw_s32", "dense_1x5_context",
                "spike_projection_1x1_S1", "add_requant_align", "recurrent_lif", "nearest_upsample2x", "mean_fixed_6x6",
                "height_mean_fixed2")

# Evidence table (README section 12): id -> (source at HARDWARE_SNAPSHOT_COMMIT, certainty). The certainty of a mixed item
# is a '+' join (E07: the cycle count 548 is stated, the formula behind it an estimate).
EVIDENCE: Dict[str, Tuple[str, str]] = {
    "E01": ("hardware/fpga/soc/ENGINE_CSR_V0.md:25-47 (CSR map)", "stated"),
    "E02": ("hardware/fpga/soc/ENGINE_CSR_V0.md:45; hardware/fpga/soc/rtl/eits_engine_top.v:269-281,299-312 "
            "(SRC window, one vector broadcast to all 12 PE)", "stated"),
    "E03": ("hardware/fpga/soc/ENGINE_CSR_V0.md:46; hardware/fpga/soc/rtl/eits_engine_top.v:128-134,282-294 "
            "(WEIGHT window)", "stated"),
    "E04": ("hardware/fpga/soc/ENGINE_CSR_V0.md:49-65 (RESULT layout, arithmetic)", "stated"),
    "E05": ("hardware/fpga/soc/ENGINE_CSR_V0.md:37,40 (N <= 8 pixels, K <= 4 blocks)", "stated"),
    "E06": ("hardware/fpga/soc/rtl/eits_engine_top.v:180-194,370-394 (windows have no reset; ENGINE_CSR_V0.md:68 says "
            "otherwise)", "stated"),
    "E07": ("hardware/fpga/soc/ENGINE_CSR_V0.md:120 (548 cycles at N=8, K=4); formula 4+N(48+5K)", "stated+estimate"),
    "E08": ("hardware/fpga/soc/ENGINE_CSR_V0.md:20,121 (32-bit accesses, 4 wait states); 12/17 AHB cycles per word",
            "stated+estimate"),
    "E09": ("hardware/fpga/soc/rtl/eits_soc_top.v:133-138; hardware/fpga/soc/rtl/eits_soc_top_v1.v:161-166; "
            "hardware/fpga/soc/rtl/eits_soc_top_v2.v:206-211; hardware/fpga/soc/V2_ARCH.md:37; "
            "hardware/fpga/soc/STATUS_20261107.md:55 (DDR_H port terminated in all three tops)", "stated"),
    "E10": ("firmware/target/ae350_smoke/bsp/ae350_soc.h:22-31; firmware/target/ae350_smoke/bsp/link.ld:4-5,18-23 "
            "(DLM/ILM sizes, link map, predecessor FLASH ceiling 2 MiB)", "stated"),
    "E11": ("hardware/fpga/rtl/eits_weight_bank.v:16-26; docs/Specification.md:824 (weight-bank row layout)", "stated"),
    "E12": ("hardware/fpga/rtl/eits_weight_bank.v:51-55; docs/Specification.md:819 (LEGACY32 / BULK256 streams)", "stated"),
    "E13": ("hardware/fpga/rtl/eits_conv_tile_controller.v:263-266,287-294,310-346,549,603-605 (conv command fields, "
            "lane rules, tile and profile limits)", "stated"),
    "E14": ("hardware/fpga/rtl/eits_weight_bank.v:19; hardware/fpga/rtl/eits_conv_tile_controller.v:263-266 "
            "(dense row index = group*K + k)", "stated"),
    "E15": ("hardware/fpga/rtl/eits_dw_row_formatter.v:473-474; hardware/fpga/rtl/eits_stem_row_formatter.v:17-18; "
            "hardware/fpga/rtl/eits_ocr_chunk_formatter.v:16-17 (DW/STEM/OCR row content read from header comments)",
            "inferred"),
    "E16": ("hardware/fpga/rtl/eits_lif_serial_join.v:284-290,484-498 (LIF configuration vector)", "stated"),
    "E17": ("hardware/fpga/rtl/eits_add_pair_controller.v:269-283 (ADD schema: C == 32, three planes)", "stated"),
    "E18": ("no upsample module in hardware/fpga/rtl (absence)", "stated"),
    "E19": ("hardware/fpga/rtl/eits_mean96_service_frontend.v:3 (DECLARED_PROPOSAL, not linked)", "stated"),
    "E20": ("software/ml/integer_ops.py; docs/Specification.md:836-845 (HOST operators, HOST/RTL equality)", "stated"),
    "E21": ("docs/Specification.md:230-238 (store sizes)", "stated"),
    "E22": ("hardware/fpga/soc/STATUS_20261107.md:17,47; docs/Specification.md:981-982 (clock rates)", "stated"),
    "E23": ("hardware/fpga/soc/STATUS_20261107.md:9,52-55,67 (nothing ran on a board; what is missing)", "stated"),
    "E24": ("docs/Specification.md:953-958 (HOST / engine / CPU split)", "stated"),
    "E25": ("docs/Specification.md:909-912 (slot factors)", "stated"),
    "E26": ("docs/Specification.md:939-940; hardware/fpga/soc/V2_ARCH.md:32,51 (DDR3)", "stated"),
}
# Vietnamese label of the certainty, README column "Nhan".
CERTAINTY_VI = {"stated": "NÊU", "inferred": "SUY", "estimate": "ƯL", "stated+estimate": "NÊU; ƯL"}

# Assumptions of the performance estimate [estimate] (README section 9). Every constant can be overridden.
ASSUMPTIONS: Dict[str, Any] = {
    "neural_mhz": 50,
    "ahb_cycles_per_access": {"100": 12, "80": 13, "67": 15, "50": 17, "25": 28},   # CDC model, core side unmeasured
    "ahb_mhz": 50,
    "extra_ahb_cycles": 0,          # AE350 core / bridge latency in front of EXTS: unmeasured
    "cpu_mhz": 800,
    "c_gather_per_byte": 4.0,       # CPU cycles per SRC byte to build the 32-bit words (im2col)
    "c_mac": 5.0,                   # CPU cycles per MAC of a C kernel
    "c_rq": 40.0,                   # CPU cycles per requantised element (S32 x U24 RNE, 56-bit product on RV32)
    "c_add": 90.0,                  # per add_requant_align output element
    "c_lif": 60.0,                  # per LIF element
    "c_up": 2.0,                    # per upsampled output byte
    "c_mean": 3.0,                  # per mean input element
    "c_partial_add": 2.0,           # per S32 partial-sum add (split-K)
    "polls_per_job": 2,             # status reads that are not hidden behind the engine run
    "ctrl_writes_per_job": 3,       # ST_CFG, JOB_SUBMIT, W1C IRQ_STATUS
}
ESTIMATE_TAG = "[estimate]"
ESTIMATE_EXCLUDED = "preprocess, decode, NMS, tracker, CTC, memory feasibility"
SLOT_FACTOR_NOTE = "Specification.md:909-912: 1.25-1.37 for the v1 graphs, not recomputed"
MEMORY_DEFINITION = ("tensors alive while node i runs: inputs + output + earlier tensors still needed, inclusive "
                     "intervals, no in-place reuse (service_budget_v2 definition)")
ARENA_ALGORITHM = ("first-fit-decreasing by (-size, produced, name); size aligned up to 64; lowest offset not overlapping "
                   "lifetime-overlapping placed tensors")
DLM_BYTES, ILM_BYTES, STACK_BYTES = 65536, 65536, 8192        # E10
OUTPUT_RETENTION_NOTE = ("tensors[].last_use: a graph output has last_use = number of nodes (kept until the end of the frame, "
                         "not until its last consumer); any other tensor has the index of its last consuming node, or of its "
                         "producer when no node consumes it; the peak and the arena plan use this convention")


class HandoffError(Exception):
    """A generated artifact, a package or a check does not satisfy the contract (CLI exit 1)."""


class UsageError(HandoffError):
    """Bad parameter, unreadable input or refused output location (CLI exit 2)."""


# ------------------------------------------------------------------------------------------------------- helpers
def cdiv(a: int, b: int) -> int:
    return -(-a // b)


def sha256_hex(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def _json_default(value: Any) -> Any:
    if isinstance(value, np.integer):
        return int(value)
    if isinstance(value, np.floating):
        return float(value)
    if isinstance(value, np.bool_):
        return bool(value)
    if isinstance(value, np.ndarray):
        return value.tolist()
    raise TypeError("not JSON serialisable: " + type(value).__name__)


def pretty_json_bytes(value: Any) -> bytes:
    """Canonical package JSON: sorted keys, indent 1, ASCII, trailing newline (the bundle manifest form)."""
    return (json.dumps(value, sort_keys=True, indent=1, ensure_ascii=True, allow_nan=False,
                       default=_json_default) + "\n").encode("ascii")


def load_canonical_json(raw: bytes, where: str) -> Any:
    """Parse a package JSON file and require that its bytes are the canonical form (``pretty_json_bytes``)."""
    try:
        value = json.loads(raw.decode("ascii"))
    except (ValueError, UnicodeDecodeError) as error:
        raise HandoffError(f"{where}: not JSON ({type(error).__name__})") from error
    if pretty_json_bytes(value) != raw:
        raise HandoffError(f"{where}: JSON is not in canonical form")
    return value


def vi_int(value: int) -> str:
    """Vietnamese thousands separator: 1474560 -> '1.474.560'."""
    return f"{int(value):,}".replace(",", ".")


def vi_float(value: float, decimals: int) -> str:
    """Vietnamese decimal comma: 0.426, 2 -> '0,43'."""
    return f"{float(value):.{int(decimals)}f}".replace(".", ",")


def ext_for_dtype(dtype: str) -> str:
    """File extension of a numpy dtype string: |i1 .s8, |u1 .u8, <i2 .s16, <i4 .s32."""
    try:
        return {"|i1": ".s8", "|u1": ".u8", "<i2": ".s16", "<i4": ".s32"}[np.dtype(dtype).str]
    except (KeyError, TypeError) as error:
        raise HandoffError("DTYPE_EXTENSION " + str(dtype)) from error


def le_bytes(array: np.ndarray) -> bytes:
    """C-order little-endian bytes of an integer array (contract dtype kept, ``>`` byte order converted)."""
    dtype = np.dtype(array.dtype)
    if dtype.itemsize > 1 and dtype.byteorder == ">":
        dtype = dtype.newbyteorder("<")
    return np.ascontiguousarray(array.astype(dtype, copy=False)).tobytes(order="C")


def signed_bits(bound: int) -> int:
    """Two's-complement width that holds every value in [-bound, bound]."""
    return int(bound).bit_length() + 1


# ----------------------------------------------------------------------------------------------- hex text
def hex_text(data: bytes, width_bits: int) -> str:
    """``$readmemh`` text: one line per ``width_bits`` chunk, the first byte of a chunk (lowest address) is the least
    significant, so it ends the line. A short last chunk is zero padded. ``width_bits`` is a positive multiple of 8."""
    if not isinstance(width_bits, int) or width_bits <= 0 or width_bits % 8:
        raise ValueError("HEX_WIDTH")
    step = width_bits // 8
    if len(data) % step:
        data = data + b"\x00" * (-len(data) % step)
    return "".join(data[offset:offset + step][::-1].hex() + "\n" for offset in range(0, len(data), step))


def parse_hex_text(text: str, width_bits: int) -> bytes:
    """Inverse of ``hex_text``: every non-empty line holds exactly ``width_bits / 4`` hex digits."""
    if not isinstance(width_bits, int) or width_bits <= 0 or width_bits % 8:
        raise ValueError("HEX_WIDTH")
    digits = width_bits // 4
    out = []
    for number, line in enumerate(text.split("\n")):
        if not line:
            continue
        if len(line) != digits or re.fullmatch(r"[0-9a-fA-F]+", line) is None:
            raise ValueError(f"HEX_LINE {number + 1}")
        out.append(bytes.fromhex(line)[::-1])
    return b"".join(out)


# --------------------------------------------------------------------------------------- graph geometry and tensors
def conv_class(node: Mapping[str, Any]) -> str:
    """Layer-program ``class`` of a conv-like node; a geometry outside the four mapped profiles raises."""
    kh, kw = node["kernel_hw"]
    groups, cin, cout = node["groups"], node["input_shape_chw"][0], node["output_shape_chw"][0]
    if node["op"] == "conv2d_spike_accumulate":
        if groups == 1 and (kh, kw) == (1, 1):
            return "spike_projection_1x1_S1"
    elif groups > 1 and groups == cin == cout and (kh, kw) == (3, 3):
        return "depthwise_3x3"
    elif groups == 1 and (kh, kw) == (3, 3) and cin in (1, 3):
        return "stem_3x3"
    elif groups == 1 and (kh, kw) == (1, 1):
        return "pointwise_1x1" if node["requant"] else "head_1x1_raw_s32"
    elif groups == 1 and (kh, kw) == (1, 5):
        return "dense_1x5_context"
    raise HandoffError(f"UNSUPPORTED_CONV_CLASS {node['name']}")


def node_class(node: Mapping[str, Any]) -> str:
    if node["op"] in CONV_OPS:
        return conv_class(node)
    if node["op"] not in NODE_OPS:
        raise HandoffError(f"UNSUPPORTED_OP {node['name']} {node['op']}")
    return node["op"]


def conv_geometry(node: Mapping[str, Any]) -> Dict[str, Any]:
    """Geometry of a conv-like node (layer program ``geometry``). ``padding_read_tblr`` is the padding that is really read:
    a stride-2 axis of even size never reads its bottom / right padding."""
    cin, height, width = node["input_shape_chw"]
    cout, out_h, out_w = node["output_shape_chw"]
    kh, kw = node["kernel_hw"]
    sh, sw = node["stride_hw"]
    pt, pb, pl, pr = node["padding_tblr"]
    groups = node["groups"]
    if cin % groups or cout % groups:
        raise HandoffError(f"GROUPS {node['name']}")
    if (out_h, out_w) != ((height + pt + pb - kh) // sh + 1, (width + pl + pr - kw) // sw + 1):
        raise HandoffError(f"CONV_GEOMETRY {node['name']}")
    cin_g = cin // groups
    terms = cin_g * kh * kw
    blocks = cdiv(terms, SIMD)
    return {"kernel_hw": [kh, kw], "stride_hw": [sh, sw], "padding_tblr": [pt, pb, pl, pr],
            "padding_read_tblr": [pt, max(0, (out_h - 1) * sh + kh - pt - height), pl,
                                  max(0, (out_w - 1) * sw + kw - pl - width)],
            "groups": groups, "cin_per_group": cin_g, "cout": cout, "terms": terms,
            "reduction_order": "(cin_per_group,kh,kw)", "k_blocks16": blocks, "k_tail_zero_terms": blocks * SIMD - terms,
            "out_groups12": cdiv(cout, LANES), "out_pixels": out_h * out_w}


def tensor_dtype(bits: int) -> str:
    try:
        return {8: "|i1", 1: "|u1", 32: "<i4"}[bits]
    except KeyError as error:
        raise HandoffError(f"TENSOR_BITS {bits}") from error


def tensor_table(graph: Mapping[str, Any]) -> List[Dict[str, Any]]:
    """Every tensor of the graph (input first, then node outputs in execution order) with its lifetime. ``last_use`` is the
    index of the last consuming node, ``len(layers)`` for a graph output, the producing node for a dangling tensor."""
    nodes = graph["layers"]
    count = len(nodes)
    source = graph["input"]
    table = [{"name": source["id"], "shape_chw": list(source["shape_chw"]), "bits": int(source["bits"]), "produced": -1}]
    for index, node in enumerate(nodes):
        table.append({"name": node["output"], "shape_chw": list(node["output_shape_chw"]),
                      "bits": int(node["output_bits"]), "produced": index})
    names = [row["name"] for row in table]
    if len(set(names)) != len(names):
        raise HandoffError("TENSOR_NAME_DUPLICATE")
    outputs = {output["id"] for output in graph["outputs"]}
    consumers: Dict[str, List[int]] = {name: [] for name in names}
    for index, node in enumerate(nodes):
        for name in node["inputs"]:
            if name not in consumers or table[names.index(name)]["produced"] >= index:
                raise HandoffError(f"INPUT_NOT_PRODUCED {node['name']} {name}")
            consumers[name].append(index)
    for row in table:
        elements = int(np.prod(row["shape_chw"], dtype=np.int64))
        used = consumers[row["name"]]
        is_output = row["name"] in outputs
        row.update({"dtype": tensor_dtype(row["bits"]), "elements": elements, "bytes": cdiv(elements * row["bits"], 8),
                    "consumers": list(used), "is_graph_output": is_output,
                    "last_use": count if is_output else (max(used) if used else row["produced"])})
    return table


def _live_bytes(sizes: Sequence[int], table: Sequence[Mapping[str, Any]], count: int) -> Tuple[int, int]:
    best, at = 0, 0
    for index in range(count):
        total = sum(size for size, row in zip(sizes, table) if row["produced"] <= index <= row["last_use"])
        if total > best:
            best, at = total, index
    return best, at


def peak_live(table: Sequence[Mapping[str, Any]], count: int) -> Tuple[int, int]:
    """(bytes, node index) of the largest set of tensors alive while one node runs (first node wins a tie)."""
    return _live_bytes([row["bytes"] for row in table], table, count)


def lane12_padded_bytes(row: Mapping[str, Any]) -> int:
    channels, height, width = row["shape_chw"]
    return cdiv(cdiv(channels, LANES) * LANES * height * width * row["bits"], 8)


def plan_arena(table: Sequence[Mapping[str, Any]], align: int = 64) -> Tuple[List[Dict[str, Any]], int]:
    """Static arena plan [estimate]: first-fit-decreasing by (-size, produced, name), sizes aligned up, lowest offset that
    does not overlap a placed tensor whose inclusive lifetime overlaps. The persistent state is not in the arena.
    Returns the placements ``{tensor, offset, size}`` sorted by (offset, producer, name) and the arena size."""
    items = sorted(table, key=lambda row: (-row["bytes"], row["produced"], row["name"]))
    placed: List[Tuple[Mapping[str, Any], int, int]] = []
    for row in items:
        size = row["bytes"] + (-row["bytes"] % align)
        busy = sorted((offset, offset + extent) for other, offset, extent in placed
                      if not (other["last_use"] < row["produced"] or row["last_use"] < other["produced"]))
        offset = 0
        for low, high in busy:
            if offset + size <= low:
                break
            offset = max(offset, high)
        placed.append((row, offset, size))
    arena = max((offset + size for _, offset, size in placed), default=0)
    placed.sort(key=lambda item: (item[1], item[0]["produced"], item[0]["name"]))
    return [{"tensor": row["name"], "offset": offset, "size": size} for row, offset, size in placed], arena


# ---------------------------------------------------------------------------------------------------- weight images
def pack_rows192(weights: np.ndarray) -> Tuple[np.ndarray, int, int]:
    """ROWS192: int8 OIHW weights -> ``rows[G*K][12][16]`` int8 (A6.7 weight-bank row layout, README section 5.1).

    ``flat[o][t] = W[o].reshape(-1)[t]`` with ``t = (cin_per_group, kh, kw)``; ``G = ceil(Cout/12)``, ``K = ceil(terms/16)``;
    ``rows[g*K + k][pe][j] = flat[12g + pe][16k + j]``, zero when ``12g + pe >= Cout`` or ``16k + j >= terms``. One row is
    192 bytes (byte ``pe*16 + j``). One formula for DENSE, STEM, depthwise and OCR."""
    array = np.asarray(weights)
    if array.dtype != np.int8 or array.ndim != 4 or array.size == 0:
        raise ValueError("ROWS192_WEIGHTS")
    cout = array.shape[0]
    flat = array.reshape(cout, -1)
    terms = flat.shape[1]
    groups, blocks = cdiv(cout, LANES), cdiv(terms, SIMD)
    padded = np.zeros((groups * LANES, blocks * SIMD), dtype=np.int8)
    padded[:cout, :terms] = flat
    rows = padded.reshape(groups, LANES, blocks, SIMD).transpose(0, 2, 1, 3).reshape(groups * blocks, LANES, SIMD)
    return np.ascontiguousarray(rows), groups, blocks


def unpack_rows192(rows: Any, cout: int, terms: int) -> np.ndarray:
    """Inverse of ``pack_rows192`` -> int8 ``[cout, terms]``; the padding (spare output lanes, K tail) must be zero."""
    groups, blocks = cdiv(cout, LANES), cdiv(terms, SIMD)
    if isinstance(rows, (bytes, bytearray, memoryview)):
        rows = np.frombuffer(rows, dtype=np.int8)
    array = np.asarray(rows)
    if array.dtype != np.int8 or array.size != groups * blocks * ROW_BYTES:
        raise ValueError("ROWS192_SHAPE")
    padded = array.reshape(groups, blocks, LANES, SIMD).transpose(0, 2, 1, 3).reshape(groups * LANES, blocks * SIMD)
    if padded[cout:, :].any() or padded[:, terms:].any():
        raise ValueError("ROWS192_NONZERO_PADDING")
    return np.ascontiguousarray(padded[:cout, :terms])


def pack_params_g12(bias: Optional[np.ndarray], multipliers: Optional[np.ndarray], shifts: Optional[np.ndarray],
                    requant: bool, cout: Optional[int] = None) -> np.ndarray:
    """PARAM_G12: ``uint32[G][36]`` = ``bias[12]`` (two's complement), ``M[12]`` (U24 zero-extended), ``SH[12]`` (U6
    zero-extended) per group of 12 output lanes (README section 5.2). Lanes past ``Cout`` and the lanes of a raw head
    (``requant`` false) have M = SH = 0; spare lanes have bias 0. ``bias`` None means a layer without bias (zeros)."""
    if bias is None:
        if cout is None:
            raise ValueError("PARAMS_G12_COUT")
    else:
        cout = int(np.asarray(bias).shape[0])
    groups = cdiv(cout, LANES)
    out = np.zeros((groups * 3 * LANES,), dtype=np.uint32).reshape(groups, 3 * LANES)
    padded = np.zeros(groups * LANES, dtype=np.int64)
    if bias is not None:
        padded[:cout] = np.asarray(bias).astype(np.int64)
    out[:, :LANES] = (padded & 0xFFFFFFFF).astype(np.uint32).reshape(groups, LANES)
    if requant:
        if multipliers is None or shifts is None:
            raise ValueError("PARAMS_G12_REQUANT")
        for column, values, upper in ((LANES, multipliers, (1 << 24) - 1), (2 * LANES, shifts, 55)):
            values = np.asarray(values).astype(np.int64)
            if values.shape != (cout,) or int(values.min()) < 0 or int(values.max()) > upper:
                raise ValueError("PARAMS_G12_RANGE")
            padded = np.zeros(groups * LANES, dtype=np.int64)
            padded[:cout] = values
            out[:, column:column + LANES] = padded.astype(np.uint32).reshape(groups, LANES)
    return out


def unpack_params_g12(words: Any, cout: int, requant: bool) -> Tuple[np.ndarray, Optional[np.ndarray], Optional[np.ndarray]]:
    """Inverse of ``pack_params_g12`` -> (bias int32, multipliers uint32 | None, shifts uint8 | None). Spare lanes must
    be zero, a raw head must carry M = SH = 0, M must be U24 and SH at most 55."""
    groups = cdiv(cout, LANES)
    if isinstance(words, (bytes, bytearray, memoryview)):
        words = np.frombuffer(words, dtype="<u4")
    array = np.asarray(words)
    if array.dtype.kind not in "iu" or array.size != groups * 3 * LANES:
        raise ValueError("PARAMS_G12_SHAPE")
    array = array.astype(np.uint32).reshape(groups, 3 * LANES)
    bias, mult, shift = (array[:, i * LANES:(i + 1) * LANES].reshape(-1) for i in range(3))
    if bias[cout:].any() or mult[cout:].any() or shift[cout:].any():
        raise ValueError("PARAMS_G12_SPARE_LANE")
    live_bias = np.ascontiguousarray(bias[:cout]).astype("<u4").view("<i4").astype(np.int32)
    if not requant:
        if mult[:cout].any() or shift[:cout].any():
            raise ValueError("PARAMS_G12_RAW_HEAD_NONZERO")
        return live_bias, None, None
    if int(mult[:cout].max()) >= 1 << 24 or int(shift[:cout].max()) > 55:
        raise ValueError("PARAMS_G12_RANGE")
    return live_bias, mult[:cout].astype(np.uint32), shift[:cout].astype(np.uint8)


def pack_lif_cfg2944(thresholds: Any, multipliers: Any, shifts: Any) -> bytes:
    """LIF_CFG2944 (README section 5.3): 64 channels x 46 bit, channel i at bit ``46*i``: ``[23:0]`` current multiplier,
    ``[29:24]`` current shift, ``[45:30]`` threshold; bit k of the vector is bit ``k % 8`` of byte ``k // 8`` (368 B)."""
    if not (len(thresholds) == len(multipliers) == len(shifts) == LIF_CHANNELS):
        raise ValueError("LIF_CHANNELS")
    value = 0
    for channel in range(LIF_CHANNELS):
        threshold, multiplier, shift = int(thresholds[channel]), int(multipliers[channel]), int(shifts[channel])
        if not (1 <= threshold <= LIF_THRESHOLD_MAX and 0 <= multiplier < 1 << 24 and 0 <= shift <= LIF_SHIFT_MAX):
            raise ValueError("LIF_FIELD_RANGE")
        value |= (multiplier | (shift << 24) | (threshold << 30)) << (LIF_FIELD_BITS * channel)
    return value.to_bytes(LIF_CFG_BYTES, "little")


def unpack_lif_cfg2944(data: bytes) -> Tuple[np.ndarray, np.ndarray, np.ndarray]:
    """Inverse of ``pack_lif_cfg2944`` -> (thresholds int16, current multipliers uint32, current shifts uint8). Refused:
    a threshold outside 1..32767 and a shift above 55, the same ranges the RTL refuses (eits_lif_serial_join.v:287-289)."""
    if len(data) != LIF_CFG_BYTES:
        raise ValueError("LIF_CFG_BYTES")
    value = int.from_bytes(data, "little")
    mask = (1 << LIF_FIELD_BITS) - 1
    fields = [(value >> (LIF_FIELD_BITS * i)) & mask for i in range(LIF_CHANNELS)]
    thresholds = np.array([f >> 30 for f in fields], dtype=np.int64)
    shifts = np.array([(f >> 24) & 0x3F for f in fields], dtype=np.uint8)
    if int(thresholds.min()) < 1 or int(thresholds.max()) > LIF_THRESHOLD_MAX:
        raise ValueError("LIF_THRESHOLD_RANGE")
    if int(shifts.max()) > LIF_SHIFT_MAX:
        raise ValueError("LIF_SHIFT_RANGE")
    return (thresholds.astype(np.int16), np.array([f & 0xFFFFFF for f in fields], dtype=np.uint32), shifts)


# --------------------------------------------------------------------------------------------- slice job arithmetic
def _wrap32(value: int) -> int:
    value &= 0xFFFFFFFF
    return value - (1 << 32) if value >= 1 << 31 else value


def _rne_div(value: int, shift: int) -> int:
    """Round-half-even of ``value / 2**shift`` on python ints: RNE on the magnitude, sign restored (written independently
    of ``integer_ops._rne`` on purpose: the slice model is a second opinion)."""
    negative = value < 0
    magnitude = -value if negative else value
    quotient = magnitude >> shift
    if shift:
        remainder = magnitude & ((1 << shift) - 1)
        half = 1 << (shift - 1)
        if remainder > half or (remainder == half and quotient & 1):
            quotient += 1
    return -quotient if negative else quotient


def slice_job_model(src: Any, wgt: Any, bias: Sequence[int], multipliers: Sequence[int], shifts: Sequence[int],
                    relu_all: bool, skip_rq: bool) -> List[Dict[str, Any]]:
    """Arithmetic of one V0.9 slice job (E04), python-int arithmetic, no use of ``integer_ops``.

    ``src`` ``[n][nb][16]`` S8 (one vector per pixel and block, broadcast to all 12 lanes), ``wgt`` ``[nb][12][16]`` S8,
    ``bias`` / ``multipliers`` (U24) / ``shifts`` (U6) per lane. Per pixel and lane: ``total = bias + sum dot16``; outside
    S32 -> ``mac_error`` and the wrapped value is kept; ``SKIP_RQ`` zeroes RQ8 / SCALED32 / FLAGS_B / rq_error; otherwise
    ``SH > 55`` -> RQ8 = SCALED32 = 0 with both error flags, else ``v = RNE(ACC*M / 2**SH)``, ``RQ8 = clamp(v, lo, 127)``
    (``lo = 0`` with RELU_ALL), ``SCALED32 = v`` when it fits S32 (else 0 + ``scaled32_error``)."""
    source = np.asarray(src, dtype=np.int64)
    weights = np.asarray(wgt, dtype=np.int64)
    if source.ndim != 3 or source.shape[2] != SIMD or weights.ndim != 3 or weights.shape[1:] != (LANES, SIMD):
        raise ValueError("SLICE_JOB_SHAPE")
    n, nb = source.shape[0], source.shape[1]
    if not (1 <= n <= SLICE_MAX_PIX and 1 <= nb <= SLICE_MAX_BLOCKS and weights.shape[0] == nb):
        raise ValueError("SLICE_JOB_LIMITS")
    if not (len(bias) == len(multipliers) == len(shifts) == LANES):
        raise ValueError("SLICE_JOB_PARAMS")
    results = []
    for pixel in range(n):
        sums = np.einsum("bi,bli->l", source[pixel], weights)
        acc, rq8, scaled = [], [], []
        mac_error = rq_error = scaled_error = 0
        for lane in range(LANES):
            total = int(bias[lane]) + int(sums[lane])
            if not -(1 << 31) <= total < 1 << 31:
                mac_error |= 1 << lane
            value = _wrap32(total)
            acc.append(value)
            if skip_rq:
                rq8.append(0)
                scaled.append(0)
            elif int(shifts[lane]) > 55:
                rq8.append(0)
                scaled.append(0)
                rq_error |= 1 << lane
                scaled_error |= 1 << lane
            else:
                result = _rne_div(value * int(multipliers[lane]), int(shifts[lane]))
                rq8.append(max(0 if relu_all else -128, min(127, result)))
                if -(1 << 31) <= result < 1 << 31:
                    scaled.append(result)
                else:
                    scaled.append(0)
                    scaled_error |= 1 << lane
        results.append({"acc": acc, "rq8": rq8, "scaled32": scaled, "flags_a": mac_error | (rq_error << 16),
                        "flags_b": scaled_error})
    return results


def result_words(pixel: Mapping[str, Any]) -> List[int]:
    """The 32 RESULT words of one pixel (E04): 0..11 ACC, 12..14 RQ8 (lane 4j in byte 0 of word 12+j), 15 reserved,
    16..27 SCALED32, 28 FLAGS_A, 29 FLAGS_B, 30..31 reserved."""
    words = [0] * 32
    for lane in range(LANES):
        words[lane] = pixel["acc"][lane] & 0xFFFFFFFF
        words[16 + lane] = pixel["scaled32"][lane] & 0xFFFFFFFF
    for word in range(3):
        words[12 + word] = sum((pixel["rq8"][4 * word + k] & 0xFF) << (8 * k) for k in range(4))
    words[28], words[29] = pixel["flags_a"] & 0xFFFFFFFF, pixel["flags_b"] & 0xFFFFFFFF
    return words


RESULT_WORD_INDEXES = tuple(range(0, 15)) + tuple(range(16, 30))      # documented words; 15, 30, 31 are reserved


def _bytes_to_words(raw: bytes) -> List[int]:
    return [int.from_bytes(raw[i:i + 4], "little") for i in range(0, len(raw), 4)]


def im2col_job(x: np.ndarray, node: Mapping[str, Any], pixel_first: int, n: int, block_first: int, blocks: int) -> np.ndarray:
    """SRC vectors of a dense job (README section 7.3): ``[n][blocks][16]`` int64. Output pixel ``pix = y*OW + x``,
    reduction element ``t = c*kh*kw + ky*kw + kx``, value ``X[c][y*sh + ky - pt][x*sw + kx - pl]`` inside the tensor and 0
    outside; ``t >= terms`` is 0. Block ``b`` of the job holds elements ``16*(block_first + b) .. +15``."""
    if node["groups"] != 1:
        raise ValueError("IM2COL_DENSE_ONLY")
    cin, height, width = x.shape
    kh, kw = node["kernel_hw"]
    sh, sw = node["stride_hw"]
    pt, _, pl, _ = node["padding_tblr"]
    out_w = node["output_shape_chw"][2]
    terms = cin * kh * kw
    t = SIMD * block_first + np.arange(SIMD * blocks, dtype=np.int64)
    valid = t < terms
    tc = np.minimum(t, terms - 1)
    channel, rest = tc // (kh * kw), tc % (kh * kw)
    ky, kx = rest // kw, rest % kw
    pix = pixel_first + np.arange(n, dtype=np.int64)
    yy = (pix // out_w)[:, None] * sh + ky[None, :] - pt
    xx = (pix % out_w)[:, None] * sw + kx[None, :] - pl
    inside = (yy >= 0) & (yy < height) & (xx >= 0) & (xx < width) & valid[None, :]
    values = x[np.broadcast_to(channel[None, :], yy.shape), np.clip(yy, 0, height - 1), np.clip(xx, 0, width - 1)]
    return (values.astype(np.int64) * inside).reshape(n, blocks, SIMD)


def slice_node_flags(node: Mapping[str, Any], geom: Mapping[str, Any]) -> Dict[str, Any]:
    """chunks / split-K / raw / SKIP_RQ / RELU_ALL decisions of a dense node (README section 7.4)."""
    chunks = cdiv(geom["k_blocks16"], SLICE_MAX_BLOCKS)
    raw = not node["requant"]
    skip = chunks > 1 or raw
    relu = node["activation"] == "relu"
    return {"chunks": chunks, "raw": raw, "skip_rq": skip, "layer_relu": relu, "relu_all": relu and not skip,
            "chunk_blocks": [min(SLICE_MAX_BLOCKS, geom["k_blocks16"] - SLICE_MAX_BLOCKS * c) for c in range(chunks)]}


def st_cfg_value(n: int, nb: int, relu_all: bool, skip_rq: bool) -> int:
    """ST_CFG: ``[3:0]`` N_PIX-1, ``[6:4]`` K_BLOCKS-1, ``[8]`` RELU_ALL, ``[9]`` SKIP_RQ (E01)."""
    return (n - 1) | ((nb - 1) << 4) | (int(relu_all) << 8) | (int(skip_rq) << 9)


def engine_cycles(n: int, nb: int, skip_rq: bool) -> int:
    """Engine cycles of one job [inferred from the sequencer, checked only at N=8, K=4 = 548: E07]."""
    return 4 + n * ((40 if skip_rq else 48) + 5 * nb)


def slice_sample_positions(pixels: int, groups: int, which: str) -> Tuple[int, int, int, int]:
    """(pixel_first, n_pix, group) of the ``first`` / ``last`` sample job of a node with ``pixels`` output pixels and
    ``groups`` output groups: first = pixel group 0 and channel group 0, last = the last of each."""
    pixel_groups = cdiv(pixels, SLICE_MAX_PIX)
    if which == "first":
        return 0, min(SLICE_MAX_PIX, pixels), 0
    if which == "last":
        first = SLICE_MAX_PIX * (pixel_groups - 1)
        return first, pixels - first, groups - 1
    raise ValueError("SLICE_SAMPLE_WHICH")


def build_slice_job(node: Mapping[str, Any], geom: Mapping[str, Any], rows: np.ndarray, params_words: np.ndarray,
                    x_in: np.ndarray, group: int, chunk: int, pixel_first: int, n: int) -> Dict[str, Any]:
    """One slice job of a dense node (README sections 7.2-7.4): window contents from ROWS192 / PARAM_G12 / the real input
    tensor, plus the RESULT words that the arithmetic model gives."""
    flags = slice_node_flags(node, geom)
    blocks_total, groups = geom["k_blocks16"], geom["out_groups12"]
    if not (0 <= group < groups and 0 <= chunk < flags["chunks"] and 1 <= n <= SLICE_MAX_PIX):
        raise ValueError("SLICE_JOB_INDEX")
    nb = flags["chunk_blocks"][chunk]
    first_row = group * blocks_total + SLICE_MAX_BLOCKS * chunk
    wgt = rows[first_row:first_row + nb]
    record = params_words[group]
    bias = [int(v) if v < 1 << 31 else int(v) - (1 << 32) for v in record[:LANES]] if chunk == 0 else [0] * LANES
    mult = [int(v) for v in record[LANES:2 * LANES]]
    shift = [int(v) for v in record[2 * LANES:]]
    src = im2col_job(x_in, node, pixel_first, n, SLICE_MAX_BLOCKS * chunk, nb)
    results = slice_job_model(src, wgt, bias, mult, shift, flags["relu_all"], flags["skip_rq"])
    live = min(LANES, geom["cout"] - LANES * group)
    return {"n_pix": n, "nb": nb, "group": group, "chunk": chunk, "chunks": flags["chunks"], "pixel_first": pixel_first,
            "live": live, "relu_all": flags["relu_all"], "skip_rq": flags["skip_rq"], "bias": bias, "mult": mult,
            "shift": shift, "src": src, "wgt": wgt, "results": results,
            "st_cfg": st_cfg_value(n, nb, flags["relu_all"], flags["skip_rq"])}


def csr_job_text(job: Mapping[str, Any], model: str, node_index: int, node_name: str, which: str, case: str) -> str:
    """CSR trace of a job (README section 6.6): ``#`` comment, ``W <offset> <value>`` 32-bit write at ENGINE_BASE+offset,
    ``WAIT`` poll JOB_DONE, ``E <offset> <value>`` expected RESULT word. Self-contained: enable, weights, parameters, source,
    ST_CFG, submit, wait, expected words, W1C of IRQ_STATUS[0]."""
    lines = [
        f"# {SCHEMA_SLICEJOB_TEXT} {SCOPE} production_export=false",
        f"# model={model} node_index={node_index} node={node_name} which={which} case={case} pixel_first={job['pixel_first']} "
        f"n_pix={job['n_pix']} group={job['group']} chunk={job['chunk']} chunks={job['chunks']}",
        f"# k_blocks={job['nb']} st_cfg=0x{job['st_cfg']:08x} relu_all={int(job['relu_all'])} skip_rq={int(job['skip_rq'])} "
        f"live_lanes={job['live']} engine_base=0x{ENGINE_BASE:08X}",
        "# W <offset 8 hex> <value 8 hex>: 32-bit write at ENGINE_BASE+offset; WAIT: poll JOB_DONE (IRQ_STATUS bit 0); a "
        "reader must also stop on FAULT (IRQ_STATUS bit 1) and use a loop cap (README section 7.9);",
        "# E <offset 8 hex> <value 8 hex>: expected read of a RESULT word. Reserved RESULT words are not listed."]

    def write(offset: int, value: int) -> None:
        lines.append("W %08x %08x" % (offset, value & 0xFFFFFFFF))

    write(OFF_CTRL, 1)
    for index, word in enumerate(_bytes_to_words(le_bytes(np.asarray(job["wgt"], dtype=np.int8)))):
        write(OFF_WEIGHT + 4 * index, word)
    for base, values in ((OFF_BIAS, job["bias"]), (OFF_RQ_M, job["mult"]), (OFF_RQ_SH, job["shift"])):
        for lane in range(LANES):
            write(base + 4 * lane, values[lane])
    src = np.asarray(job["src"], dtype=np.int8)
    for pixel in range(job["n_pix"]):
        for block in range(job["nb"]):
            for k, word in enumerate(_bytes_to_words(le_bytes(src[pixel, block]))):
                write(OFF_SRC + 16 * (4 * pixel + block) + 4 * k, word)
    write(OFF_ST_CFG, job["st_cfg"])
    write(OFF_JOB_SUBMIT, 1)
    lines.append("WAIT")
    for pixel in range(job["n_pix"]):
        words = result_words(job["results"][pixel])
        for index in RESULT_WORD_INDEXES:
            lines.append("E %08x %08x" % (OFF_RESULT + RESULT_PIXEL_STRIDE * pixel + 4 * index, words[index]))
    write(OFF_IRQ_STATUS, 1)
    return "\n".join(lines) + "\n"


class SliceCsrModel:
    """Minimal CSR-level model of the V0.9 slice for replaying ``.csr.txt`` traces (E01-E05): window storage, ST_CFG,
    JOB_SUBMIT, and the arithmetic of ``slice_job_model``. Windows persist across jobs; no bus-error / BUSY modelling."""

    def __init__(self) -> None:
        self.enabled = False
        self.st_cfg = 0x037                                # reset value (ENGINE_CSR_V0.md:40)
        self.bias = [0] * LANES
        self.mult = [0] * LANES
        self.shift = [0] * LANES
        self.src_words = [0] * 128
        self.wgt_words = [0] * 192
        self.submitted = False
        self.result: Dict[int, List[int]] = {}
        self.jobs = 0

    def write(self, offset: int, value: int) -> None:
        value &= 0xFFFFFFFF
        if offset == OFF_CTRL:
            self.enabled = bool(value & 1)
        elif offset == OFF_IRQ_STATUS:
            pass                                           # W1C of JOB_DONE
        elif offset == OFF_JOB_SUBMIT:
            if not self.enabled or value == 0:
                raise HandoffError("CSR_SUBMIT_REFUSED (ENABLE=0 or code 0)")
            self.submitted = True
        elif offset == OFF_ST_CFG:
            self.st_cfg = value & 0x3FF
        elif OFF_BIAS <= offset < OFF_BIAS + 4 * LANES and offset % 4 == 0:
            self.bias[(offset - OFF_BIAS) // 4] = value - (1 << 32) if value >= 1 << 31 else value
        elif OFF_RQ_M <= offset < OFF_RQ_M + 4 * LANES and offset % 4 == 0:
            self.mult[(offset - OFF_RQ_M) // 4] = value & 0xFFFFFF
        elif OFF_RQ_SH <= offset < OFF_RQ_SH + 4 * LANES and offset % 4 == 0:
            self.shift[(offset - OFF_RQ_SH) // 4] = value & 0x3F
        elif OFF_SRC <= offset < OFF_SRC + 4 * len(self.src_words) and offset % 4 == 0:
            self.src_words[(offset - OFF_SRC) // 4] = value
        elif OFF_WEIGHT <= offset < OFF_WEIGHT + 4 * len(self.wgt_words) and offset % 4 == 0:
            self.wgt_words[(offset - OFF_WEIGHT) // 4] = value
        else:
            raise HandoffError(f"CSR_WRITE_OFFSET 0x{offset:08x}")

    def wait(self) -> None:
        if not self.submitted:
            raise HandoffError("CSR_WAIT_WITHOUT_SUBMIT")
        self.submitted = False
        n, nb = (self.st_cfg & 0xF) + 1, ((self.st_cfg >> 4) & 0x7) + 1
        if n > SLICE_MAX_PIX or nb > SLICE_MAX_BLOCKS:
            raise HandoffError("CSR_ST_CFG_RANGE")
        src = np.zeros((n, nb, SIMD), dtype=np.int64)
        for pixel in range(n):
            for block in range(nb):
                base = 4 * (4 * pixel + block)
                raw = b"".join(w.to_bytes(4, "little") for w in self.src_words[base:base + 4])
                src[pixel, block] = np.frombuffer(raw, dtype=np.int8)
        wgt = np.frombuffer(b"".join(w.to_bytes(4, "little") for w in self.wgt_words[:48 * nb]),
                            dtype=np.int8).reshape(nb, LANES, SIMD)
        results = slice_job_model(src, wgt, self.bias, self.mult, self.shift, bool(self.st_cfg >> 8 & 1),
                                  bool(self.st_cfg >> 9 & 1))
        self.result = {pixel: result_words(res) for pixel, res in enumerate(results)}
        self.jobs += 1

    def read_result(self, offset: int) -> int:
        pixel, rest = divmod(offset - OFF_RESULT, RESULT_PIXEL_STRIDE)
        if not (0 <= pixel < SLICE_MAX_PIX) or rest % 4 or rest // 4 not in RESULT_WORD_INDEXES or pixel not in self.result:
            raise HandoffError(f"CSR_READ_OFFSET 0x{offset:08x}")
        return self.result[pixel][rest // 4]


def replay_csr_text(text: str, model: Optional[SliceCsrModel] = None) -> Tuple[SliceCsrModel, int]:
    """Replay a ``.csr.txt`` trace; every ``E`` line must equal the model's RESULT word. Returns (model, E lines checked);
    the first violation raises ``HandoffError``."""
    model = SliceCsrModel() if model is None else model
    checked = 0
    for number, raw in enumerate(text.split("\n"), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split()
        try:
            if parts[0] == "W" and len(parts) == 3:
                model.write(int(parts[1], 16), int(parts[2], 16))
            elif parts[0] == "WAIT" and len(parts) == 1:
                model.wait()
            elif parts[0] == "E" and len(parts) == 3:
                got, want = model.read_result(int(parts[1], 16)), int(parts[2], 16)
                if got != want:
                    raise HandoffError(f"E line mismatch offset {parts[1]}: model {got:08x} file {want:08x}")
                checked += 1
            else:
                raise HandoffError("unknown line")
        except (ValueError, HandoffError) as error:
            raise HandoffError(f"line {number}: {error}") from error
    return model, checked


# -------------------------------------------------------------------------------------------- performance estimate
def merged_assumptions(overrides: Optional[Mapping[str, Any]] = None) -> Dict[str, Any]:
    """The default ``ASSUMPTIONS`` with ``overrides`` applied (unknown names and non-numbers are refused)."""
    merged: Dict[str, Any] = {key: (dict(value) if isinstance(value, dict) else value) for key, value in ASSUMPTIONS.items()}
    for key, value in (overrides or {}).items():
        if key not in merged:
            raise UsageError("UNKNOWN_ASSUMPTION " + str(key))
        if key == "ahb_cycles_per_access":
            if not isinstance(value, dict) or any(not isinstance(v, int) or v < 1 for v in value.values()):
                raise UsageError("ASSUMPTION_TYPE " + key)
            merged[key] = {str(k): int(v) for k, v in value.items()}
        elif isinstance(value, bool) or not isinstance(value, (int, float)) or not np.isfinite(value) or value < 0:
            raise UsageError("ASSUMPTION_TYPE " + key)
        else:
            merged[key] = value
    if isinstance(merged["neural_mhz"], float) and merged["neural_mhz"].is_integer():
        merged["neural_mhz"] = int(merged["neural_mhz"])
    if str(merged["neural_mhz"]) not in merged["ahb_cycles_per_access"]:
        raise UsageError("NEURAL_MHZ must be one of " + "|".join(sorted(merged["ahb_cycles_per_access"], key=int)))
    for key in ("ahb_mhz", "cpu_mhz"):
        if merged[key] <= 0:
            raise UsageError("ASSUMPTION_TYPE " + key)
    return merged


def slice_plan(pixels: int, terms: int, cout: int, requant: bool, assumptions: Optional[Mapping[str, Any]] = None
               ) -> Dict[str, Any]:
    """Job / bus-word / engine-cycle totals of one dense node on the V0.9 slice, weights-stationary loop (README
    section 7.4): for every (group g, chunk c) the WEIGHT window and the parameters are written once, then for every group
    of 8 pixels: SRC words, ST_CFG, JOB_SUBMIT, wait, RESULT words, W1C. [estimate: counts are exact for that loop].
    ``gather_excess_s`` [estimate]: summed over the jobs, the CPU gather of a job beyond the engine run of that same job."""
    a = merged_assumptions() if assumptions is None else assumptions
    blocks, groups = cdiv(terms, SIMD), cdiv(cout, LANES)
    chunks = cdiv(blocks, SLICE_MAX_BLOCKS)
    split = chunks > 1
    skip = split or not requant
    pixel_groups = cdiv(pixels, SLICE_MAX_PIX)
    full, rest = divmod(pixels, SLICE_MAX_PIX)
    job_sizes = [(SLICE_MAX_PIX, full)] + ([(rest, 1)] if rest else [])      # (pixels of a job, number of such jobs)
    engine_hz, cpu_hz = a["neural_mhz"] * 1e6, a["cpu_mhz"] * 1e6
    totals = {"jobs": 0, "engine_cycles": 0, "src_words": 0, "wgt_words": 0, "par_words": 0, "res_words": 0, "ctrl": 0,
              "gather_bytes": 0, "gather_excess_s": 0.0}
    for group in range(groups):
        live = min(LANES, cout - LANES * group)
        for chunk in range(chunks):
            nb = min(SLICE_MAX_BLOCKS, blocks - SLICE_MAX_BLOCKS * chunk)
            totals["wgt_words"] += nb * 48
            totals["par_words"] += 3 * LANES
            totals["jobs"] += pixel_groups
            totals["engine_cycles"] += 4 * pixel_groups + pixels * ((40 if skip else 48) + 5 * nb)
            totals["src_words"] += pixels * nb * 4
            totals["gather_bytes"] += pixels * nb * SIMD
            totals["res_words"] += pixels * ((live if skip else cdiv(live, 4)) + 1)
            totals["ctrl"] += pixel_groups * (a["ctrl_writes_per_job"] + a["polls_per_job"])
            for n_pix, count in job_sizes:
                engine_s = (4 + n_pix * ((40 if skip else 48) + 5 * nb)) / engine_hz
                gather_s = n_pix * nb * SIMD * a["c_gather_per_byte"] / cpu_hz
                totals["gather_excess_s"] += count * max(0.0, gather_s - engine_s)
    totals.update(chunks=chunks, split=split, skip_rq=skip, blocks=blocks, groups=groups, pixel_groups=pixel_groups)
    return totals


def _estimate_core(graph: Mapping[str, Any], a: Mapping[str, Any]) -> Dict[str, Any]:
    t_access = (a["ahb_cycles_per_access"][str(a["neural_mhz"])] + a["extra_ahb_cycles"]) / (a["ahb_mhz"] * 1e6)
    cpu_hz = a["cpu_mhz"] * 1e6
    parts = {"bus": 0.0, "engine": 0.0, "cpu_nodes": 0.0, "cpu_post": 0.0, "gather_excess": 0.0}
    cpu_only = 0.0
    jobs = accesses = 0
    reload_words = 0                                        # words written again if nothing persisted between jobs
    for node in graph["layers"]:
        op = node["op"]
        out_elements = int(np.prod(node["output_shape_chw"], dtype=np.int64))
        in_elements = int(np.prod(node["input_shape_chw"], dtype=np.int64))
        if op in CONV_OPS:
            geom = conv_geometry(node)
            macs = geom["cout"] * geom["terms"] * geom["out_pixels"]
            requant = bool(node["requant"])
            cpu_only += (macs * a["c_mac"] + (out_elements * a["c_rq"] if requant else 0)) / cpu_hz
            if node["groups"] == 1:
                plan = slice_plan(geom["out_pixels"], geom["terms"], geom["cout"], requant, a)
                words = plan["src_words"] + plan["wgt_words"] + plan["par_words"] + plan["res_words"] + plan["ctrl"]
                engine = plan["engine_cycles"] / (a["neural_mhz"] * 1e6)
                post = 0.0
                if plan["split"]:
                    post = (out_elements * (plan["chunks"] - 1) * a["c_partial_add"]
                            + (out_elements * a["c_rq"] if requant else 0)) / cpu_hz
                parts["bus"] += words * t_access
                parts["engine"] += engine
                parts["gather_excess"] += plan["gather_excess_s"]      # per job (README section 9), not netted per node
                parts["cpu_post"] += post
                jobs += plan["jobs"]
                accesses += words
                per_load = [min(SLICE_MAX_BLOCKS, plan["blocks"] - SLICE_MAX_BLOCKS * c) * 48 + 3 * LANES
                            for c in range(plan["chunks"])]
                reload_words += plan["groups"] * sum((plan["pixel_groups"] - 1) * w for w in per_load)
            else:
                parts["cpu_nodes"] += (macs * a["c_mac"] + (out_elements * a["c_rq"] if requant else 0)) / cpu_hz
        else:
            per_element = {"add_requant_align": (out_elements, a["c_add"]), "recurrent_lif": (out_elements, a["c_lif"]),
                           "nearest_upsample2x": (out_elements, a["c_up"]), "mean_fixed_6x6": (in_elements, a["c_mean"]),
                           "height_mean_fixed2": (in_elements, a["c_mean"])}
            if op not in per_element:
                raise HandoffError(f"ESTIMATE_OP {node['name']} {op}")
            count, cycles = per_element[op]
            seconds = count * cycles / cpu_hz
            parts["cpu_nodes"] += seconds
            cpu_only += seconds
    total = parts["bus"] + parts["engine"] + parts["gather_excess"] + parts["cpu_nodes"] + parts["cpu_post"]
    return {"parts": parts, "total": total, "jobs": jobs, "accesses": accesses, "cpu_only": cpu_only,
            "reload_words": reload_words, "t_access": t_access}


def estimate_model(graph: Mapping[str, Any], assumptions: Optional[Mapping[str, Any]] = None) -> Dict[str, Any]:
    """Frames (coarse) or ROIs per second upper bound of the MINIMAL demo [estimate]: the V0.9 slice fed word by word
    through its CSR windows by the AE350 CPU (dense convolutions on the slice, everything else on the CPU). Method and
    constants: README section 9; every constant is in ``assumptions`` and the output. Excludes preprocessing, head decode,
    NMS, tracker, CTC and the question whether the tensors fit in memory."""
    a = merged_assumptions(assumptions)
    base = _estimate_core(graph, a)
    parts, total = base["parts"], base["total"]

    def with_changes(**changes: Any) -> Dict[str, Any]:
        return _estimate_core(graph, dict(a, **changes))

    free = parts["engine"] + parts["gather_excess"] + parts["cpu_nodes"] + parts["cpu_post"]
    reuse_off = total + base["reload_words"] * base["t_access"]
    d0, d1 = (with_changes(c_mac=float(c)) for c in (0, 1))
    slope = (d1["total"] - d1["cpu_only"]) - (d0["total"] - d0["cpu_only"])
    breakeven = None if slope == 0 else -(d0["total"] - d0["cpu_only"]) / slope
    neural = {mhz: with_changes(neural_mhz=mhz)["total"] for mhz in (25, 100)}
    extra8 = with_changes(extra_ahb_cycles=8)["total"]
    unit = "frames/s" if graph.get("semantic_task_id") == "perception_coarse" else "ROI/s"
    return {"tag": ESTIMATE_TAG, "unit": unit, "neural_mhz": a["neural_mhz"], "fps_upper_bound": 1.0 / total,
            "seconds_per_unit": total, "breakdown_seconds": dict(parts), "bus_accesses": base["accesses"],
            "jobs": base["jobs"], "cpu_only_baseline": {"seconds": base["cpu_only"], "fps": 1.0 / base["cpu_only"]},
            "breakeven_cpu_cycles_per_mac": breakeven,
            "what_if": {"bus_free_fps": 1.0 / free, "no_weight_reuse_fps": 1.0 / reuse_off,
                        "extra_ahb_cycles_8_fps": 1.0 / extra8, "neural_25_fps": 1.0 / neural[25],
                        "neural_100_fps": 1.0 / neural[100]},
            "assumptions": a, "method": "README section 9", "excluded": ESTIMATE_EXCLUDED}


def _is_complete(assumptions: Mapping[str, Any]) -> bool:
    return set(assumptions) == set(ASSUMPTIONS)


def estimate_from_assumptions(graph: Mapping[str, Any], assumptions: Mapping[str, Any]) -> Dict[str, Any]:
    """Recompute an estimate from the stored (complete) assumptions, as ``verify`` does."""
    if not _is_complete(assumptions):
        raise HandoffError("ASSUMPTIONS_INCOMPLETE")
    return estimate_model(graph, merged_assumptions(assumptions))


# ------------------------------------------------------------------------------------------------- weight images set
def build_weight_images(graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]]) -> Dict[str, Any]:
    """ROWS192 and PARAM_G12 images of one model (layers concatenated in graph order, no gaps: a row set is a multiple of
    192 B, and 192 = 3 x 64) with their per-layer index, plus LIF_CFG2944 for a graph with ``recurrent_lif``."""
    rows_chunks: List[bytes] = []
    param_chunks: List[bytes] = []
    rows_layers: List[Dict[str, Any]] = []
    param_layers: List[Dict[str, Any]] = []
    rows_offset = param_offset = 0
    lif_cfg = None
    lif_node = None
    for index, node in enumerate(graph["layers"]):
        if node["op"] in CONV_OPS:
            fields = layers[node["name"]]
            weights = fields["weights"]
            cout, terms = weights.shape[0], int(np.prod(weights.shape[1:], dtype=np.int64))
            rows, groups, blocks = pack_rows192(weights)
            blob = rows.tobytes()
            rows_layers.append({"index": index, "layer": node["name"], "cout": int(cout), "terms": terms, "G": groups,
                                "K": blocks, "rows": int(rows.shape[0]), "offset_bytes": rows_offset, "nbytes": len(blob),
                                "sha256": sha256_hex(blob)})
            rows_chunks.append(blob)
            rows_offset += len(blob)
            words = pack_params_g12(fields.get("bias"), fields.get("multipliers"), fields.get("shifts"),
                                    bool(node["requant"]), int(cout))
            raw = words.astype("<u4").tobytes()
            param_layers.append({"index": index, "layer": node["name"], "groups": groups, "offset_bytes": param_offset,
                                 "nbytes": len(raw), "sha256": sha256_hex(raw)})
            param_chunks.append(raw)
            param_offset += len(raw)
        elif node["op"] == "recurrent_lif":
            if lif_cfg is not None:
                raise HandoffError("LIF_COUNT: more than one recurrent_lif node")
            fields = layers[node["name"]]
            lif_cfg = pack_lif_cfg2944(fields["thresholds"], fields["current_multipliers"], fields["current_shifts"])
            lif_node = node["name"]
    return {"rows192": b"".join(rows_chunks), "rows192_layers": rows_layers, "params_g12": b"".join(param_chunks),
            "params_g12_layers": param_layers, "lif_cfg": lif_cfg, "lif_node": lif_node}


# ------------------------------------------------------------------------------------------------------ layer program
def collect_evidence_ids(value: Any) -> set:
    """Every evidence id named in an ``evidence`` list anywhere inside ``value`` (the top-level mapping is skipped)."""
    found: set = set()

    def walk(item: Any) -> None:
        if isinstance(item, dict):
            for key, child in item.items():
                if key == "evidence":
                    if isinstance(child, list):
                        found.update(child)
                else:
                    walk(child)
        elif isinstance(item, list):
            for child in item:
                walk(child)

    walk(value)
    return found


def evidence_block(ids: Sequence[str]) -> Dict[str, Dict[str, str]]:
    return {i: {"source": EVIDENCE[i][0], "certainty": EVIDENCE[i][1]} for i in sorted(ids)}


KIND_OF_CLASS = {"stem_3x3": "STEM", "depthwise_3x3": "DW", "pointwise_1x1": "DENSE", "head_1x1_raw_s32": "DENSE",
                 "dense_1x5_context": "OCR", "spike_projection_1x1_S1": "DENSE_S1"}


def output_tiles(kind: str, out_h: int, out_w: int) -> List[Tuple[int, int]]:
    """Output tiles of a conv in raster order: at most 8 x 16 pixels (STEM exactly 8 x 16, OCR 1 x 16 with a 1 x 8 edge)."""
    tile_h, tile_w = (1, 16) if kind == "OCR" else (8, 16)
    tiles = []
    y = 0
    while y < out_h:
        height = min(tile_h, out_h - y)
        x = 0
        while x < out_w:
            width = min(tile_w, out_w - x)
            tiles.append((height, width))
            x += width
        y += height
    return tiles


def _native_profile(kind: str, node: Mapping[str, Any]) -> bool:
    stride, pads = tuple(node["stride_hw"]), tuple(node["padding_tblr"])
    if kind in ("DENSE", "DENSE_S1"):
        return stride == (1, 1) and pads == (0, 0, 0, 0)
    if kind == "DW":
        return pads == (1, 1, 1, 1) and stride[0] in (1, 2) and stride[1] in (1, 2)
    if kind == "STEM":
        return stride == (2, 2) and pads == (1, 1, 1, 1)
    return stride == (1, 1) and pads == (0, 0, 2, 2)                      # OCR


def full_conv_plan(node: Mapping[str, Any], geom: Mapping[str, Any], cls: str) -> Dict[str, Any]:
    """Command plan of a conv node on the frozen conv tile x OC12 controller (E13, E14); derived from the RTL limits and
    checked arithmetic only, never simulated."""
    kind = KIND_OF_CLASS[cls]
    cin, _, _ = node["input_shape_chw"]
    cout, out_h, out_w = node["output_shape_chw"]
    sh, sw = geom["stride_hw"]
    blocks, groups = geom["k_blocks16"], geom["out_groups12"]
    tiles = output_tiles(kind, out_h, out_w)
    limits = {"channels_le_128": cin <= 128 and cout <= 128, "plane_le_61440": out_h * out_w <= 61440,
              "weight_rows_le_512": groups * blocks <= 512, "native_profile_geometry": _native_profile(kind, node),
              "tile_inputs_le_5120": all(h * w * blocks <= 5120 for h, w in tiles)}
    if kind in ("DENSE", "DENSE_S1"):
        limits["dense_tile_inputs_le_1024"] = all(h * w * blocks <= 1024 for h, w in tiles)
    elif kind == "STEM":
        limits["stem_tiles_exactly_8x16"] = all(tile == (8, 16) for tile in tiles)
    elif kind == "OCR":
        limits["ocr_tile_width_8_or_16"] = all(w in (8, 16) for _, w in tiles)
    else:
        limits["dw_tile_le_8x16"] = all(h <= 8 and w <= 16 for h, w in tiles)
        limits["dw_patch_le_17x33"] = 7 * sh + 3 <= 17 and 15 * sw + 3 <= 33
    tail = geom["terms"] - SIMD * (blocks - 1)
    tile_h, tile_w = max(h for h, _ in tiles), max(w for _, w in tiles)
    rule = {"STEM": "fixed 8x16 output tiles", "OCR": "1x16 output tiles, one 1x8 edge tile when OW % 16 == 8",
            "DW": "output tiles <= 8x16; patch (th-1)*sh+3 x (tw-1)*sw+3 <= 17x33",
            "DENSE": "output tiles <= 8x16 pixels, T*K <= 1024", "DENSE_S1": "output tiles <= 8x16 pixels, T*K <= 1024"}[kind]
    return {"kind": kind, "limits": limits, "limits_ok": all(limits.values()),
            "command_plan": {"format": 0 if node["requant"] else 1, "tile_rule": rule, "tiles": len(tiles),
                             "commands": len(tiles) * groups, "K": blocks, "G": groups, "weight_rows": groups * blocks,
                             "row_base_rule": "group*K", "tail_mask": "0x%04X" % ((1 << tail) - 1),
                             "flags": {"dw_sh2": kind == "DW" and sh == 2, "dw_sw2": kind == "DW" and sw == 2,
                                       "stem_gray": kind == "STEM" and cin == 1,
                                       "ocr_edge8": kind == "OCR" and any(w == 8 for _, w in tiles),
                                       "dense_packed_s1": kind == "DENSE_S1"},
                             "ideal_issue_cycles": out_h * out_w * blocks * groups,
                             "patch_hw": [(tile_h - 1) * sh + geom["kernel_hw"][0], (tile_w - 1) * sw + geom["kernel_hw"][1]]}}


def executes_on_minimal(node: Mapping[str, Any], geom: Optional[Mapping[str, Any]], assumptions: Mapping[str, Any]
                        ) -> Dict[str, Any]:
    """Where the node runs in the MINIMAL demo (the V0.9 slice fed by CSR, everything it cannot do on the CPU)."""
    op = node["op"]
    if op in CONV_OPS and node["groups"] == 1:
        flags = slice_node_flags(node, geom)
        plan = slice_plan(geom["out_pixels"], geom["terms"], geom["cout"], bool(node["requant"]), assumptions)
        nb0 = flags["chunk_blocks"][0]
        n_full = min(SLICE_MAX_PIX, geom["out_pixels"])
        mode = "dense_job_raw_acc" if flags["raw"] else ("dense_job_split_k" if flags["chunks"] > 1 else "dense_job")
        reason = (f"Dense dot-product: {geom['terms']} terms = {geom['k_blocks16']} block(s) of 16; {geom['out_groups12']} "
                  "group(s) of 12 lanes; CPU builds the SRC vectors (E02) and writes the WEIGHT window from ROWS192 (E03); "
                  + ("raw S32 head: the ACC words are read (E04)." if flags["raw"] else "requant on the slice lanes (E04)."))
        if flags["chunks"] > 1:
            reason += (f" {flags['chunks']} chunks of <=4 blocks, SKIP_RQ partial jobs, bias only in chunk 0, CPU sums S32"
                       + ("" if flags["raw"] else " and requantises") + " (no accumulate-in port, E05).")
        words = {"weights_per_load": 48 * nb0, "params_per_load": 3 * LANES, "src_per_full_job": n_full * nb0 * 4,
                 "result_per_full_job": n_full * ((LANES if flags["skip_rq"] else 3) + 1), "control_per_job": 5}
        return {"unit": "slice", "mode": mode, "reason": reason, "evidence": ["E01", "E02", "E03", "E04", "E05"],
                "certainty": "stated",
                "slice": {"terms": geom["terms"], "k_blocks": geom["k_blocks16"], "k_chunks": flags["chunks"],
                          "chunk_blocks": flags["chunk_blocks"], "out_groups12": geom["out_groups12"],
                          "pixels": geom["out_pixels"], "pixel_groups8": plan["pixel_groups"], "jobs": plan["jobs"],
                          "split_k": flags["chunks"] > 1, "skip_rq": flags["skip_rq"], "relu_all": flags["relu_all"],
                          "relu_on_cpu": flags["layer_relu"] and flags["skip_rq"] and not flags["raw"],
                          "result_read": "acc+flags_a" if flags["skip_rq"] else "rq8+flags_a",
                          "st_cfg_full_job": "0x%03X" % st_cfg_value(n_full, nb0, flags["relu_all"], flags["skip_rq"]),
                          "engine_cycles_full_job": engine_cycles(n_full, nb0, flags["skip_rq"]), "words": words}}
    if op in CONV_OPS:
        return {"unit": "cpu", "mode": "cpu_depthwise",
                "reason": ("the slice broadcasts one 16-element activation vector to all 12 PEs (E02), so lane l cannot read "
                           "its own channel; emulation = one job per (channel, 8 pixels) with 1 useful lane of 12 and 9 of 16 "
                           "elements [estimate]: CPU kernel (9 MAC per output) instead."),
                "evidence": ["E02"], "certainty": "stated",
                "cpu_alternative": {"slice_sparse_jobs": node["output_shape_chw"][0] * cdiv(geom["out_pixels"], SLICE_MAX_PIX),
                                    "useful_lane_fraction": "1/12", "useful_element_fraction": "9/16"}}
    mode, why = {"add_requant_align": ("cpu_add_requant", "the slice has no ADD path; two RNE legs and one clamp on the CPU"),
                 "recurrent_lif": ("cpu_lif", "the slice has no LIF; the CPU keeps the S16 membrane state"),
                 "nearest_upsample2x": ("cpu_upsample", "the slice has no upsample path; 2x2 copy on the CPU"),
                 "mean_fixed_6x6": ("cpu_mean", "the slice has no mean path; (sum+18)//36 on the CPU"),
                 "height_mean_fixed2": ("cpu_mean", "the slice has no mean path; (a+b+1)//2 on the CPU")}[op]
    return {"unit": "cpu", "mode": mode, "reason": why + " (E20).", "evidence": ["E20"], "certainty": "stated"}


def executes_on_full(node: Mapping[str, Any], geom: Optional[Mapping[str, Any]], cls: str) -> Dict[str, Any]:
    """Where the node would run on the frozen RTL engine (stage modules in hardware/fpga/rtl, not integrated, never
    simulated as a whole): conv profile and limits, LIF, ADD schema, or the missing blocks."""
    op = node["op"]
    if op in CONV_OPS:
        plan = full_conv_plan(node, geom, cls)
        kind = plan["kind"]
        blocks, groups = geom["k_blocks16"], geom["out_groups12"]
        text = {"STEM": f"Frozen STEM profile: tile exactly 8x16, patch 17x33, K={blocks} "
                        f"({'gray 9 taps' if node['input_shape_chw'][0] == 1 else 'RGB 27 taps'} + zero tail); row content "
                        "read from the formatter header (E15).",
                "DW": "Frozen DW profile: K=1, tail 0x01FF, tile <= 8x16 (E13); one activation vector per lane (E13, E15).",
                "DENSE": f"Frozen DENSE profile: Cin<={128}, K=ceil(Cin/16)={blocks}; row base = group*K (E13, E14).",
                "DENSE_S1": "Frozen DENSE profile on a packed S1 source: the spike store layout must be converted to the "
                            "source-pool layout [inferred] (E13, E15).",
                "OCR": f"Frozen OCR profile: Cin 128, K=40, 1x16 tiles with a 1x8 edge tile; {groups} groups x {blocks} rows "
                       f"= {groups * blocks} rows (E13, E15)."}[kind]
        if not node["requant"]:
            text += " Raw S32 head: command format 1; the head tensor is drained per tile (E21)."
        if not plan["limits_ok"]:
            status = "outside_schema"
            text += " A frozen limit is violated (see limits)."
        else:
            status = "native_needs_repack" if kind == "DENSE_S1" else "native"
        evidence = ["E13", "E14"] + (["E15"] if kind in ("STEM", "DW", "OCR", "DENSE_S1") else []) + (
            ["E21"] if not node["requant"] else [])
        certainty = "inferred" if kind in ("STEM", "DW", "OCR", "DENSE_S1") else "stated"
        return {"unit": "engine_conv", "kind": kind, "status": status, "reason": text, "evidence": evidence,
                "certainty": certainty, "command_plan": plan["command_plan"], "limits": plan["limits"],
                "limits_ok": plan["limits_ok"]}
    channels, height, width = node["output_shape_chw"]
    if op == "recurrent_lif":
        native = (channels, height, width) == (64, 24, 40)
        vectors = cdiv(channels, LANES) * height * width
        return {"unit": "engine_lif", "kind": "LIF", "status": "native" if native else "outside_schema",
                "reason": (f"eits_lif_serial_join: {vectors} vectors per frame, >= 9 cycles per vector when wired to the "
                           "standard stores (docs/Specification.md:310); configuration vector LIF_CFG2944 (E16)."
                           if native else "frozen P4 / spike store accept only 64x24x40 (E16)."),
                "evidence": ["E16"], "certainty": "stated", "limits": {"shape_64x24x40": native}, "limits_ok": native}
    if op == "add_requant_align":
        native = channels == 32 and (height, width) in ((24, 40), (48, 80), (96, 160))
        return {"unit": "engine_add", "kind": "ADD", "status": "native" if native else "outside_schema",
                "reason": ("frozen controller requires C==32 and planes 24x40/48x80/96x160, this node has "
                           f"C={channels} plane={height}x{width} (E17)."),
                "evidence": ["E17"], "certainty": "stated", "limits": {"c_eq_32_and_known_plane": native},
                "limits_ok": native}
    kind, status, text, evidence = {
        "nearest_upsample2x": ("UPSAMPLE", "no_rtl", "no upsample module in hardware/fpga/rtl (E18); 2x2 copy needs a "
                                                     "new block or the CPU.", ["E18"]),
        "mean_fixed_6x6": ("MEAN36", "unlinked", "eits_mean96_* frontends exist but are a DECLARED_PROPOSAL, not linked "
                                                 f"(E19); this node has {node['input_shape_chw'][0]} channels.", ["E19"]),
        "height_mean_fixed2": ("MEAN2", "no_frontend", "mean_vector MEAN2 exists as an arithmetic block only, no service "
                                                       "frontend (E19).", ["E19"])}[op]
    return {"unit": "cpu_or_new_rtl", "kind": kind, "status": status, "reason": text, "evidence": evidence,
            "certainty": "stated"}


def _range_of(array: np.ndarray) -> List[int]:
    return [int(array.min()), int(array.max())]


def _tensor_param(entry: Mapping[str, Any], params_offset: int, layout: Optional[str] = None) -> Dict[str, Any]:
    record = {"tensor": entry["name"], "dtype": entry["dtype"], "shape": list(entry["shape"]), "nbytes": entry["nbytes"],
              "params_bin_offset": entry["offset"], "bundle_bin_offset": params_offset + entry["offset"],
              "bundle_hex_word": (params_offset + entry["offset"]) // 4, "sha256": entry["sha256"]}
    if layout:
        record["layout"] = layout
    return record


def _quant_block(node: Mapping[str, Any], fields: Mapping[str, np.ndarray]) -> Optional[Dict[str, Any]]:
    op, name = node["op"], node["name"]
    if op in CONV_OPS:
        relu = node["activation"] == "relu"
        block: Dict[str, Any] = {"accumulator": {"bits": 32, "bias": bool(node["bias"])}}
        if node["requant"]:
            block["requant"] = {"present": True, "rounding": "RNE on magnitude, sign restored",
                                "multiplier": {"tensor": name + ".multipliers", "dtype": "<u4",
                                               "range": _range_of(fields["multipliers"]),
                                               "distinct": int(len(np.unique(fields["multipliers"])))},
                                "shift": {"tensor": name + ".shifts", "dtype": "|u1", "range": _range_of(fields["shifts"]),
                                          "distinct": int(len(np.unique(fields["shifts"])))},
                                "relu": relu, "clamp": [0 if relu else -128, 127]}
            block["output"] = {"bits": 8, "dtype": "|i1"}
        else:
            block["requant"] = {"present": False}
            block["output"] = {"bits": 32, "dtype": "<i4", "note": "raw S32 accumulator, bias included"}
        return block
    if op == "add_requant_align":
        def leg(side: str, source: str) -> Dict[str, Any]:
            multiplier, shift = fields[side + "_multipliers"], fields[side + "_shifts"]
            return {"input": source,
                    "multiplier": {"tensor": f"{name}.{side}_multipliers", "range": _range_of(multiplier),
                                   "constant": int(multiplier.min()) if multiplier.min() == multiplier.max() else None},
                    "shift": {"tensor": f"{name}.{side}_shifts", "range": _range_of(shift),
                              "constant": int(shift.min()) if shift.min() == shift.max() else None}}
        return {"legs": {"left": leg("left", node["inputs"][0]), "right": leg("right", node["inputs"][1])},
                "sum": "signed33", "clamp": [-128, 127], "relu": False}
    if op == "recurrent_lif":
        state = node["state"]
        multiplier, shift = fields["current_multipliers"], fields["current_shifts"]
        return {"leak_shift": 3, "threshold": {"tensor": name + ".thresholds", "dtype": "<i2",
                                               "range": _range_of(fields["thresholds"])},
                "current_multiplier": {"tensor": name + ".current_multipliers", "range": _range_of(multiplier)},
                "current_shift": {"tensor": name + ".current_shifts", "range": _range_of(shift)},
                "identity_current": bool(multiplier.min() == multiplier.max() == 1 and shift.min() == shift.max() == 0),
                "spike": "v>=thr", "reset": "v-thr", "state_in": state["id"], "state_out": state["id"]}
    return None


FORMULAS = {"nearest_upsample2x": "nearest: each sample copied to a 2x2 block",
            "mean_fixed_6x6": "(sum+18)//36 over exactly 6x6; inputs must be non-negative S8",
            "height_mean_fixed2": "(a+b+1)//2 over exactly 2 rows; inputs must be non-negative S8"}


def build_layer_program(model: str, graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]],
                        index: Mapping[str, Any], images: Mapping[str, Any], source: Mapping[str, Any],
                        assumptions: Optional[Mapping[str, Any]] = None) -> Dict[str, Any]:
    """The layer program of one model (``EITS_HW_HANDOFF_LAYER_PROGRAM_1``): a table for the CPU runtime and the RTL
    sequencer. ``source`` carries ``bundle_bin_sha256`` and the ``params.bin`` section (offset, nbytes, sha256).
    Deterministic: a pure function of its arguments."""
    a = merged_assumptions(assumptions)
    entries = {entry["name"]: entry for entry in index["entries"]}
    params_offset = source["params_bin"]["offset"]
    rows_by_layer = {row["layer"]: row for row in images["rows192_layers"]}
    params_by_layer = {row["layer"]: row for row in images["params_g12_layers"]}
    table = tensor_table(graph)
    count = len(graph["layers"])
    nodes: List[Dict[str, Any]] = []
    totals = {"macs": 0, "accumulates_s1": 0, "weights": 0, "biases": 0, "lif_thresholds": 0, "commands": 0, "ideal": 0,
              "slice_nodes": 0, "cpu_nodes": 0}
    op_counts: Dict[str, int] = {}
    class_counts: Dict[str, int] = {}
    status_counts = {status: 0 for status in STATUSES}
    for position, node in enumerate(graph["layers"]):
        op, name = node["op"], node["name"]
        cls = node_class(node)
        fields = layers.get(name, {})
        out_row = table[position + 1]
        row: Dict[str, Any] = {"index": position, "name": name, "op": op, "class": cls, "inputs": list(node["inputs"]),
                               "output": node["output"], "in_shape_chw": list(node["input_shape_chw"]),
                               "out_shape_chw": list(node["output_shape_chw"]), "output_bits": out_row["bits"],
                               "output_dtype": out_row["dtype"], "output_bytes": out_row["bytes"]}
        geom = None
        if op in CONV_OPS:
            geom = conv_geometry(node)
            weights_count = geom["cout"] * geom["terms"]
            work = weights_count * geom["out_pixels"]
            requant_elements = out_row["elements"] if node["requant"] else 0
            cost = {("accumulates_s1_before_sparsity" if op == "conv2d_spike_accumulate" else "macs"): work,
                    "weights": weights_count, "biases": geom["cout"] if node["bias"] else 0,
                    "out_elements": out_row["elements"], "out_bytes": out_row["bytes"], "requant_elements": requant_elements}
            totals["accumulates_s1" if op == "conv2d_spike_accumulate" else "macs"] += work
            totals["weights"] += weights_count
            totals["biases"] += cost["biases"]
            rows_info, params_info = rows_by_layer[name], params_by_layer[name]
            row.update({
                "activation_in": "S1" if op == "conv2d_spike_accumulate" else "S8", "geometry": geom,
                "activation": node["activation"], "quant": _quant_block(node, fields),
                "params": {field: _tensor_param(entries[f"{name}.{field}"], params_offset, "OIHW" if field == "weights" else None)
                           for field in sorted(fields)},
                "cost": cost,
                "packing": {"rows192": {"file": f"weights/{model}.rows192.bin", "offset_bytes": rows_info["offset_bytes"],
                                        "rows": rows_info["rows"], "G": rows_info["G"], "K": rows_info["K"],
                                        "nbytes": rows_info["nbytes"], "words32": 48 * rows_info["rows"],
                                        "beats256": 6 * rows_info["rows"], "sha256": rows_info["sha256"],
                                        "evidence": ["E11", "E14"] + (["E15"] if cls != "pointwise_1x1" else []),
                                        "certainty": "stated" if cls in ("pointwise_1x1", "head_1x1_raw_s32",
                                                                         "spike_projection_1x1_S1") else "inferred"},
                            "params_g12": {"file": f"weights/{model}.params_g12.bin", "offset_bytes": params_info["offset_bytes"],
                                           "groups": params_info["groups"], "nbytes": params_info["nbytes"],
                                           "sha256": params_info["sha256"]}}})
        else:
            cost = {"out_elements": out_row["elements"], "out_bytes": out_row["bytes"]}
            quant = _quant_block(node, fields)
            row["quant"] = quant
            if quant is None:
                row["formula"] = FORMULAS[op]
            if fields:
                row["params"] = {field: _tensor_param(entries[f"{name}.{field}"], params_offset) for field in sorted(fields)}
            if op == "recurrent_lif":
                totals["lif_thresholds"] += len(fields["thresholds"])
                row["packing"] = {"lif_cfg2944": {"file": f"weights/{model}.lif_cfg2944.bin", "bytes": LIF_CFG_BYTES,
                                                  "sha256": sha256_hex(images["lif_cfg"])}}
            row["cost"] = cost
        minimal = executes_on_minimal(node, geom, a)
        full = executes_on_full(node, geom, cls)
        row["executes_on"] = {"minimal_slice_demo": minimal, "full_engine": full}
        totals["slice_nodes" if minimal["unit"] == "slice" else "cpu_nodes"] += 1
        status_counts[full["status"]] += 1
        if "command_plan" in full:
            totals["commands"] += full["command_plan"]["commands"]
            totals["ideal"] += full["command_plan"]["ideal_issue_cycles"]
        op_counts[op] = op_counts.get(op, 0) + 1
        if op in CONV_OPS:
            class_counts[cls] = class_counts.get(cls, 0) + 1
        nodes.append(row)

    peak_bytes, peak_node = peak_live(table, count)
    padded_peak, _ = _live_bytes([lane12_padded_bytes(r) for r in table], table, count)
    placements, arena = plan_arena(table)
    state_bytes = 0
    state = None
    for node in graph["layers"]:
        if node["op"] == "recurrent_lif":
            info = node["state"]
            elements = int(np.prod(info["shape_chw"], dtype=np.int64))
            state_bytes += 2 * elements
            state = {"id": info["id"], "node": node["name"], "dtype": "<i2", "shape_chw": list(info["shape_chw"]),
                     "bytes": 2 * elements, "persistent": True, "cold_start": "old=0, state_valid=false", "leak_shift": 3,
                     "clip": "S16", "reset": "soft: v - thr"}
    largest = max(table, key=lambda r: (r["bytes"], -r["produced"]))
    fits = {"certainty": "estimate", "note": "arena + persistent state against the CPU-visible memories (E10); weights "
                                              "are not counted",
            "dlm_minus_8KiB_stack": {"capacity_bytes": DLM_BYTES - STACK_BYTES, "needs_bytes": arena + state_bytes,
                                     "fits": arena + state_bytes <= DLM_BYTES - STACK_BYTES},
            "dlm_plus_ilm": {"capacity_bytes": DLM_BYTES + ILM_BYTES, "needs_bytes": arena + state_bytes,
                             "fits": arena + state_bytes <= DLM_BYTES + ILM_BYTES}}
    estimate = estimate_model(graph, a)
    out_dtype = {8: "|i1", 32: "<i4"}
    program = {
        "schema": SCHEMA_LAYER_PROGRAM, "version": VERSION, "scope": SCOPE, "production_export": False,
        "gates": dict(GATES), "model": model, "graph_id": graph["id"], "graph_sha256": graph_sha256(graph),
        "source": {"bundle_bin_sha256": source["bundle_bin_sha256"], "params_bin": dict(source["params_bin"]),
                   "snapshot_commit": HARDWARE_SNAPSHOT_COMMIT},
        "input": {"id": graph["input"]["id"], "shape_chw": list(graph["input"]["shape_chw"]), "dtype": "|i1",
                  "bytes": table[0]["bytes"], "layout": "CHW",
                  "preprocessing_ref": f"contract/{model}/meta.json#preprocessing"},
        "outputs": [{"id": o["id"], "node": next(n["name"] for n in graph["layers"] if n["output"] == o["id"]),
                     "shape_chw": list(o["shape_chw"]), "dtype": out_dtype[o["bits"]],
                     "bits": o["bits"], "bytes": cdiv(int(np.prod(o["shape_chw"], dtype=np.int64)) * o["bits"], 8),
                     "channels": list(o.get("channels", [])), "decode_ref": f"contract/{model}/meta.json#decode",
                     "scales_ref": f"contract/{model}/meta.json#scales"} for o in graph["outputs"]],
        "state": state,
        "tensors": [{key: row[key] for key in ("name", "shape_chw", "bits", "dtype", "elements", "bytes", "produced",
                                                "last_use", "consumers", "is_graph_output")} for row in table],
        "nodes": nodes,
        "memory": {"definition": MEMORY_DEFINITION, "peak_live": {"bytes": peak_bytes, "node": graph["layers"][peak_node]["name"]},
                   "lane12_padded_peak_bytes": padded_peak, "persistent_state_bytes": state_bytes,
                   "arena_plan_estimate": {"algorithm": ARENA_ALGORITHM, "align": 64, "arena_bytes": arena,
                                           "placements": placements},
                   "fits": fits},
        "summary": {
            "nodes": count, "op_counts": dict(sorted(op_counts.items())), "conv_class_counts": dict(sorted(class_counts.items())),
            "macs": totals["macs"], "accumulates_s1": totals["accumulates_s1"], "weights": totals["weights"],
            "biases": totals["biases"], "lif_thresholds": totals["lif_thresholds"],
            "weights_plus_biases": totals["weights"] + totals["biases"],
            "with_lif_thresholds": totals["weights"] + totals["biases"] + totals["lif_thresholds"],
            "activation_memory": {"input_bytes": table[0]["bytes"], "peak_live_bytes": peak_bytes,
                                  "peak_live_node": graph["layers"][peak_node]["name"],
                                  "lane12_padded_peak_bytes": padded_peak, "arena_bytes": arena,
                                  "persistent_state_bytes": state_bytes,
                                  "largest_tensor": {"name": largest["name"], "bytes": largest["bytes"]}, "fits": fits},
            "weight_memory": {"oihw_bytes": totals["weights"], "rows192_bytes": len(images["rows192"]),
                              "rows": sum(r["rows"] for r in images["rows192_layers"]),
                              "max_layer_rows": max((r["rows"] for r in images["rows192_layers"]), default=0),
                              "params_g12_bytes": len(images["params_g12"]),
                              "bundle_params_bin_bytes": source["params_bin"]["nbytes"]},
            "minimal_slice_demo": {"slice_nodes": totals["slice_nodes"], "cpu_nodes": totals["cpu_nodes"],
                                   "jobs": estimate["jobs"], "estimate": estimate},
            "full_engine": {"status_counts": status_counts, "commands": totals["commands"],
                            "ideal_issue_cycles": totals["ideal"],
                            "ideal_ms": {str(mhz): totals["ideal"] / (mhz * 1e6) * 1e3 for mhz in (25, 50, 100)},
                            "ideal_ms_tag": ESTIMATE_TAG, "slot_factor_note": SLOT_FACTOR_NOTE}},
        "golden": {"cases": list(CASES), "file_pattern": "golden/{model}/{case}/{index:03d}_{node}{ext}",
                   "accumulator_pattern": "golden/{model}/{case}/acc/{index:03d}_{node}.s32"},
        "notes": ["bytes = ceil(elements*bits/8): a 1-bit spike map counts packed bits; golden .u8 files hold one byte per "
                  "spike (0/1)", "[estimate] values are arithmetic with the stored assumptions, not measurements",
                  "evidence ids E01..E26: README section 12; certainty stated | inferred | estimate", OUTPUT_RETENTION_NOTE]}
    lif_nodes = [n for n in graph["layers"] if n["op"] == "recurrent_lif"]
    if lif_nodes:
        shape = lif_nodes[0]["output_shape_chw"]
        vectors = cdiv(shape[0], LANES) * shape[1] * shape[2]
        program["summary"]["full_engine"].update({"lif_vectors_per_frame": vectors, "lif_min_cycles_per_vector": 9,
                                                  "lif_min_cycles_per_frame": 9 * vectors})
        program["golden"]["warm_chain"] = {"frame1_dir": f"golden/{model}/warm_chain/frame1",
                                           "chain": f"golden/{model}/warm_chain/chain.json"}
    program["evidence"] = evidence_block(sorted(collect_evidence_ids(program)))
    return program


# ---------------------------------------------------------------------------------------------- golden vectors
def rne_int64(value: np.ndarray, multiplier: np.ndarray, shift: np.ndarray) -> np.ndarray:
    """Vectorised RNE of ``value * multiplier / 2**shift`` on magnitudes (int64: the product stays below 2**55), the
    unclamped result of a requantisation. Same rule as ``integer_ops._rne``, used here to count S8 clamp events."""
    product = value * multiplier
    magnitude = np.abs(product)
    quotient = np.right_shift(magnitude, shift)
    remainder = np.bitwise_and(magnitude, np.left_shift(np.int64(1), shift) - 1)
    half = np.right_shift(np.left_shift(np.int64(1), shift), 1)
    increment = (shift != 0) & ((remainder > half) | ((remainder == half) & ((quotient & 1) != 0)))
    rounded = quotient + increment.astype(np.int64)
    return np.where(product < 0, -rounded, rounded)


def case_stats(graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]], codes: np.ndarray,
               result: Mapping[str, Any]) -> Dict[str, Any]:
    """Coverage statistics of one traced frame: S8 clamp events of every requantising conv node (RNE result above 127, or
    below -128 when there is no ReLU; ReLU zeroing is not counted), S8 saturations of every ADD node (S33 sum outside S8),
    largest |accumulator| per conv node, S16 state saturation and spike count."""
    values = dict(result["nodes"])
    values[graph["input"]["id"]] = codes
    clamp: Dict[str, int] = {}
    add_sat: Dict[str, int] = {}
    acc_max: Dict[str, int] = {}
    for node in graph["layers"]:
        fields = layers.get(node["name"], {})
        if node["op"] in CONV_OPS:
            acc = result["accumulators"][node["output"]].astype(np.int64)
            acc_max[node["name"]] = int(np.abs(acc).max())
            if node["requant"]:
                rounded = rne_int64(acc, fields["multipliers"].astype(np.int64).reshape(-1, 1, 1),
                                    fields["shifts"].astype(np.int64).reshape(-1, 1, 1))
                clamp[node["name"]] = int((rounded > 127).sum()) + (0 if node["activation"] == "relu"
                                                                  else int((rounded < -128).sum()))
        elif node["op"] == "add_requant_align":
            _, saturated = ops.add_aligned_s8(values[node["inputs"][0]], values[node["inputs"][1]],
                                              left_multiplier=fields["left_multipliers"], left_shift=fields["left_shifts"],
                                              right_multiplier=fields["right_multipliers"],
                                              right_shift=fields["right_shifts"])
            add_sat[node["name"]] = int(saturated.sum())
    stats = result.get("stats") or {}
    return {"clamp_events": clamp, "add_saturation_events": add_sat, "acc_abs_max": acc_max,
            "state_saturated_cells": int(stats.get("state_saturated_cells", 0)),
            "spike_count": int(stats.get("spike_count", 0))}


def l1_bound_bits(graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]]) -> Dict[str, int]:
    """Signed width that holds any accumulator of a conv node for ANY admitted input: ``|x| <= 128`` (1 for an S1 input),
    ``bound = |x|max * max_o sum |w[o]| + max |bias|`` (bits = ``bound.bit_length() + 1``)."""
    bits = {}
    for node in graph["layers"]:
        if node["op"] in CONV_OPS:
            fields = layers[node["name"]]
            weights = fields["weights"].astype(np.int64)
            l1 = np.abs(weights).reshape(weights.shape[0], -1).sum(axis=1).max()
            bias = int(np.abs(fields["bias"].astype(np.int64)).max()) if "bias" in fields else 0
            bound = (1 if node["op"] == "conv2d_spike_accumulate" else 128) * int(l1) + bias
            bits[node["name"]] = signed_bits(bound)
    return bits


def merge_case_stats(per_case: Sequence[Mapping[str, Any]], graph: Mapping[str, Any],
                     layers: Mapping[str, Mapping[str, np.ndarray]]) -> Dict[str, Any]:
    """Coverage of the two cold cases of a model (the ``coverage`` block of ``golden_manifest.json``)."""
    clamp: Dict[str, int] = {}
    add_sat: Dict[str, int] = {}
    acc_max: Dict[str, int] = {}
    for stats in per_case:
        for target, key in ((clamp, "clamp_events"), (add_sat, "add_saturation_events")):
            for name, count in stats[key].items():
                target[name] = target.get(name, 0) + count
        for name, value in stats["acc_abs_max"].items():
            acc_max[name] = max(acc_max.get(name, 0), value)
    l1 = l1_bound_bits(graph, layers)

    def block(counts: Mapping[str, int]) -> Dict[str, Any]:
        return {"total": sum(counts.values()), "nodes_with_events": sum(1 for v in counts.values() if v),
                "per_node": {k: v for k, v in sorted(counts.items()) if v}}

    return {"cases": len(per_case),
            "s8_conv_clamp_events": dict(block(clamp), definition="requantising conv node: RNE result > 127, or < -128 "
                                                                  "without ReLU (ReLU zeroing is not counted)"),
            "s8_add_saturation_events": dict(block(add_sat), definition="ADD node: S33 sum outside [-128, 127]"),
            "state_saturated_cells": sum(s["state_saturated_cells"] for s in per_case),
            "acc_bits_observed_max": max((signed_bits(v) for v in acc_max.values()), default=0),
            "acc_bits_l1_bound_max": max(l1.values(), default=0),
            "s32_overflow_flags": int(max(l1.values(), default=0) > S32_BITS)}     # derived: 1 only if the L1 bound can exceed S32


def warm_differs(graph: Mapping[str, Any], warm: Mapping[str, Any], cold: Mapping[str, Any]) -> Dict[str, bool]:
    """Cold-versus-warm comparison of frame 1 (state valid) with the cold frame case01: one flag per node output of the
    graph (tensor name, all nodes) and one for the P4 state. This is ``differs_from_cold_case01`` of ``chain.json``; the
    build and ``verify`` both call it."""
    flags = {node["output"]: not np.array_equal(warm["nodes"][node["output"]], cold["nodes"][node["output"]])
             for node in graph["layers"]}
    flags["state"] = not np.array_equal(warm["state"], cold["state"])
    return flags


class PackageWriter:
    """Writes the files of one package into a NEW directory and keeps the manifest records. Never overwrites; on failure
    ``cleanup`` removes exactly what this writer created."""

    def __init__(self, root: Path) -> None:
        self.root = Path(root)
        self.records: List[Dict[str, Any]] = []
        self.created_files: List[Path] = []
        self.created_dirs: List[Path] = []
        self.bytes_written = 0

    def _ensure_dir(self, directory: Path) -> None:
        missing = []
        current = directory
        while not current.exists():
            missing.append(current)
            current = current.parent
        for item in reversed(missing):
            item.mkdir()
            self.created_dirs.append(item)

    def write(self, relpath: str, data: bytes, role: str, model: Optional[str] = None) -> Dict[str, Any]:
        if role not in ROLES or relpath.startswith("/") or ".." in relpath.split("/") or "\\" in relpath:
            raise HandoffError("PACKAGE_PATH_OR_ROLE " + relpath)
        path = self.root / relpath
        self._ensure_dir(path.parent)
        with open(path, "xb") as handle:
            self.created_files.append(path)
            handle.write(data)
        record: Dict[str, Any] = {"path": relpath, "bytes": len(data), "sha256": sha256_hex(data), "role": role}
        if model is not None:
            record["model"] = model
        self.records.append(record)
        self.bytes_written += len(data)
        return record

    def write_json(self, relpath: str, value: Any, role: str, model: Optional[str] = None) -> Dict[str, Any]:
        return self.write(relpath, pretty_json_bytes(value), role, model)

    def cleanup(self) -> None:
        for path in reversed(self.created_files):
            try:
                path.unlink()
            except OSError:
                pass
        for directory in reversed(self.created_dirs):
            try:
                directory.rmdir()
            except OSError:
                pass


def read_golden_index(bundle_dir: Path) -> Dict[str, Any]:
    """The golden index of the bundle WITHOUT its ``inputs`` block (dataset paths and sample membership are neither read
    into the result nor copied): per model the cases (file name, bytes, sha256 per tensor), ``cold_start`` and the shape."""
    try:
        raw = (bundle_dir / "golden_index.json").read_bytes()
        index = json.loads(raw)
        models = {}
        for key, model in index["models"].items():
            models[key] = {"cases": model["cases"], "cold_start": bool(model["cold_start"]),
                           "input_shape_chw": list(model["input_shape_chw"])}
        schema = index.get("schema")
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        raise UsageError("GOLDEN_INDEX unreadable or malformed") from error
    if schema != "EITS_SCNN_INT8_GOLDEN_1":
        raise UsageError("GOLDEN_INDEX schema")
    return {"sha256": sha256_hex(raw), "models": models}


_SAFE_NAME = re.compile(r"^[A-Za-z0-9_][A-Za-z0-9_.\-]*$")


def _read_checked(bundle_dir: Path, entry: Mapping[str, Any], what: str) -> bytes:
    name = entry.get("file")
    if not isinstance(name, str) or _SAFE_NAME.match(name) is None:
        raise UsageError(f"GOLDEN_FILE_NAME {what}")
    try:
        raw = (bundle_dir / name).read_bytes()
    except OSError as error:
        raise UsageError(f"GOLDEN_FILE_UNREADABLE {what}") from error
    if len(raw) != entry.get("bytes") or sha256_hex(raw) != entry.get("sha256"):
        raise HandoffError(f"GOLDEN_FILE_SHA256 {what}")
    return raw


def frame_files(model: str, graph: Mapping[str, Any], prefix: str, case: str, codes: Optional[np.ndarray],
                result: Mapping[str, Any], accumulators: bool, state_in: Optional[np.ndarray] = None
                ) -> List[Tuple[str, bytes, Dict[str, Any]]]:
    """Golden files of one frame under ``golden/<model>/<prefix>/``: input (cold cases), every node output, accumulators of
    every conv node (``acc/``), the P4 state before (warm frame) and after the frame."""
    base = f"golden/{model}/{prefix}"
    files: List[Tuple[str, bytes, Dict[str, Any]]] = []

    def add(path: str, array: np.ndarray, kind: str, node: Optional[str], index: int) -> None:
        dtype = np.dtype(array.dtype).str
        files.append((path, le_bytes(array), {"model": model, "case": case, "node": node, "index": index, "kind": kind,
                                              "shape_chw": list(array.shape), "dtype": dtype}))

    if codes is not None:
        add(f"{base}/input.s8", codes, "input", None, -1)
    if state_in is not None:
        add(f"{base}/state_in.s16", state_in, "state_in", None, -1)
    for index, node in enumerate(graph["layers"]):
        array = result["nodes"][node["output"]]
        add(f"{base}/{index:03d}_{node['name']}{ext_for_dtype(np.dtype(array.dtype).str)}", array, "node_output",
            node["name"], index)
        if accumulators and node["op"] in CONV_OPS:
            add(f"{base}/acc/{index:03d}_{node['name']}.s32", result["accumulators"][node["output"]], "accumulator",
                node["name"], index)
    if result.get("state") is not None:
        add(f"{base}/state_out.s16", result["state"], "state_out", None, -1)
    return files


def _signed32(word: int) -> int:
    return word - (1 << 32) if word >= 1 << 31 else word


def _signed8(byte: int) -> int:
    return byte - 256 if byte >= 128 else byte


def combine_sample(node: Mapping[str, Any], geom: Mapping[str, Any], flags: Mapping[str, Any],
                   chunk_words: Sequence[Sequence[Sequence[int]]], group: int, pixel_first: int, n: int,
                   fields: Mapping[str, np.ndarray], acc_golden: Optional[np.ndarray], out_golden: np.ndarray
                   ) -> List[str]:
    """Combine the RESULT words of the chunk jobs of one sample as the manifest recipe says and compare with the golden
    accumulator and node output at the sampled positions. Returns the mismatch descriptions (empty = all equal).
    ``chunk_words[c][p]`` are the 32 RESULT words of pixel ``p`` of chunk ``c``."""
    problems: List[str] = []
    out_w = node["output_shape_chw"][2]
    live = min(LANES, geom["cout"] - LANES * group)
    lo = 0 if flags["layer_relu"] else -128
    for pixel in range(n):
        y, x = divmod(pixel_first + pixel, out_w)
        for lane in range(live):
            channel = LANES * group + lane
            if any(words[pixel][28] & (1 << lane) for words in chunk_words):
                problems.append(f"mac_error flag pixel {pixel} lane {lane}")
                continue
            total = sum(_signed32(words[pixel][lane]) for words in chunk_words)
            if acc_golden is not None and total != int(acc_golden[channel, y, x]):
                problems.append(f"accumulator pixel {pixel} lane {lane}")
            if flags["raw"]:
                value = total
            elif flags["chunks"] > 1:
                value = max(lo, min(127, _rne_div(total * int(fields["multipliers"][channel]), int(fields["shifts"][channel]))))
            else:
                value = _signed8((chunk_words[0][pixel][12 + lane // 4] >> (8 * (lane % 4))) & 0xFF)
            if value != int(out_golden[channel, y, x]):
                problems.append(f"output pixel {pixel} lane {lane}")
    return problems


def build_slice_samples(model: str, graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]],
                        images: Mapping[str, Any], trace: Mapping[str, Any], codes: np.ndarray,
                        paths: Mapping[str, str], acc_paths: Mapping[str, str]
                        ) -> Tuple[List[Tuple[str, bytes]], List[Dict[str, Any]]]:
    """Slice-job samples of the cold case ``case00``: for every dense (groups == 1) conv node the ``first`` job (pixel group
    0, channel group 0) and the ``last`` (last of each; dropped when identical), every chunk of it. The sample is combined
    as the recipe says and must equal the executor's accumulator and output, else ``HandoffError``."""
    values = dict(trace["nodes"])
    values[graph["input"]["id"]] = codes
    rows_index = {row["layer"]: row for row in images["rows192_layers"]}
    params_index = {row["layer"]: row for row in images["params_g12_layers"]}
    files: List[Tuple[str, bytes]] = []
    entries: List[Dict[str, Any]] = []
    for index, node in enumerate(graph["layers"]):
        if node["op"] not in CONV_OPS or node["groups"] != 1:
            continue
        geom = conv_geometry(node)
        flags = slice_node_flags(node, geom)
        info = rows_index[node["name"]]
        rows = np.frombuffer(images["rows192"][info["offset_bytes"]:info["offset_bytes"] + info["nbytes"]],
                             dtype=np.int8).reshape(info["rows"], LANES, SIMD)
        pinfo = params_index[node["name"]]
        words = np.frombuffer(images["params_g12"][pinfo["offset_bytes"]:pinfo["offset_bytes"] + pinfo["nbytes"]],
                              dtype="<u4").reshape(pinfo["groups"], 3 * LANES)
        x_in = values[node["inputs"][0]]
        seen = set()
        for which in ("first", "last"):
            pixel_first, n, group = slice_sample_positions(geom["out_pixels"], geom["out_groups12"], which)
            if (pixel_first, n, group) in seen:
                continue
            seen.add((pixel_first, n, group))
            chunk_files, chunk_words = [], []
            for chunk in range(flags["chunks"]):
                job = build_slice_job(node, geom, rows, words, x_in, group, chunk, pixel_first, n)
                text = csr_job_text(job, model, index, node["name"], which, "case00")
                path = f"slice_jobs/{model}/{index:03d}_{node['name']}.{which}.c{chunk}.csr.txt"
                files.append((path, text.encode("ascii")))
                chunk_files.append(path)
                chunk_words.append([result_words(r) for r in job["results"]])
            problems = combine_sample(node, geom, flags, chunk_words, group, pixel_first, n, layers[node["name"]],
                                      trace["accumulators"][node["output"]], trace["nodes"][node["output"]])
            if problems:
                raise HandoffError(f"SLICE_SAMPLE_MISMATCH {model} {node['name']} {which}: {problems[0]}")
            entries.append({"node_index": index, "node": node["name"], "which": which, "case": "case00",
                            "pixel_first": pixel_first, "n_pix": n, "group": group,
                            "live_lanes": min(LANES, geom["cout"] - LANES * group), "chunks": flags["chunks"],
                            "split_k": flags["chunks"] > 1, "skip_rq": flags["skip_rq"], "raw_head": flags["raw"],
                            "requant": not flags["raw"], "layer_relu": flags["layer_relu"],
                            "output_shape_chw": list(node["output_shape_chw"]), "files": chunk_files,
                            "input_file": paths[node["inputs"][0]], "output_file": paths[node["output"]],
                            "acc_file": acc_paths.get(node["output"])})
    return files, entries


# -------------------------------------------------------------------------------------------------- package build
HEX_RULE = ("one line per W-bit chunk, lowest-address byte = least significant byte = last two hex digits (identical to "
            "bundle.hex for W=32); a short last chunk is zero padded")
LAYOUT_NOTES = {
    "rows192": "rows[g*K + k][pe][j] = flat[12g + pe][16k + j] (S8), flat[o][t] = W_OIHW[o].reshape(-1)[t], "
               "t = (cin_per_group, kh, kw); padding zero; one row = 192 B (byte pe*16 + j) = one weight-bank row (E11, E14)",
    "params_g12": "per group of 12 lanes 36 little-endian u32: bias[12] (two's complement), M[12] (U24), SH[12] (U6); spare "
                  "lanes and raw heads: M = SH = 0 (E13)",
    "lif_cfg2944": "64 channels x 46 bit, channel i at bit 46*i: [23:0] current multiplier, [29:24] current shift, "
                   "[45:30] threshold (E16)"}


MANIFEST_KEYS = frozenset({"schema", "version", "scope", "production_export", "gates", "generator", "source", "options",
                           "conventions", "files"})
SOURCE_KEYS = frozenset({"bundle_bin_sha256", "bundle_bin_bytes", "bundle_manifest_sha256", "golden_index_sha256", "graphs",
                         "snapshot_commit"})
SOURCE_COPY_KEYS = ("bundle_bin_sha256", "bundle_bin_bytes", "bundle_manifest_sha256", "golden_index_sha256")
OPTION_KEYS = frozenset({"accumulators", "hex", "slice_jobs", "neural_mhz"})


def conventions_block() -> Dict[str, Any]:
    return {"endianness": "little", "activations": "CHW C-order", "weights": "OIHW",
            "reduction_order": "(cin_per_group, kh, kw)", "layouts": dict(LAYOUT_NOTES), "hex_rule": HEX_RULE}


_PATH_ROLES = (
    (re.compile(r"^README_HANDOFF_VI\.md$"), "readme", False),
    (re.compile(r"^layer_program_([a-z0-9_]+)\.json$"), "layer_program", True),
    (re.compile(r"^contract/([a-z0-9_]+)/(?:graph|index|meta)\.json$"), "contract", True),
    (re.compile(r"^contract/([a-z0-9_]+)/params\.bin$"), "contract", True),
    (re.compile(r"^weights/weights_manifest\.json$"), "weights_manifest", False),
    (re.compile(r"^weights/([a-z0-9_]+)\.rows192\.bin$"), "weights_rows192", True),
    (re.compile(r"^weights/([a-z0-9_]+)\.params_g12\.bin$"), "weights_params_g12", True),
    (re.compile(r"^weights/([a-z0-9_]+)\.lif_cfg2944\.bin$"), "weights_lif_cfg", True),
    (re.compile(r"^weights/([a-z0-9_]+)\.(?:rows192|params_g12)\.hex32$"), "weights_hex32", True),
    (re.compile(r"^weights/([a-z0-9_]+)\.rows192\.hex256$"), "weights_hex256", True),
    (re.compile(r"^weights/([a-z0-9_]+)\.lif_cfg2944\.hex2944$"), "weights_hex2944", True),
    (re.compile(r"^golden/golden_manifest\.json$"), "golden_manifest", False),
    (re.compile(r"^golden/([a-z0-9_]+)/warm_chain/chain\.json$"), "golden_manifest", True),
    (re.compile(r"^golden/([a-z0-9_]+)/(?:case\d\d|warm_chain/frame1)/input\.s8$"), "golden_input", True),
    (re.compile(r"^golden/([a-z0-9_]+)/(?:case\d\d|warm_chain/frame1)/acc/\d{3}_[A-Za-z0-9_]+\.s32$"), "golden_acc", True),
    (re.compile(r"^golden/([a-z0-9_]+)/(?:case\d\d|warm_chain/frame1)/state_(?:in|out)\.s16$"), "golden_state", True),
    (re.compile(r"^golden/([a-z0-9_]+)/(?:case\d\d|warm_chain/frame1)/\d{3}_[A-Za-z0-9_]+\.(?:s8|u8|s32)$"),
     "golden_node", True),
    (re.compile(r"^slice_jobs/slice_jobs_manifest\.json$"), "slice_jobs_manifest", False),
    (re.compile(r"^slice_jobs/([a-z0-9_]+)/\d{3}_[A-Za-z0-9_]+\.(?:first|last)\.c\d+\.csr\.txt$"), "slice_job", True))


def expected_role_and_model(path: str) -> Optional[Tuple[str, Optional[str]]]:
    """(role, model) that a package path must carry in ``manifest.json``; None for a path outside the package layout."""
    for pattern, role, has_model in _PATH_ROLES:
        match = pattern.match(path)
        if match:
            return role, (match.group(1) if has_model else None)
    return None


def source_copy(source: Mapping[str, Any]) -> Dict[str, Any]:
    """The identity of the bundle that two data manifests repeat: a flipped byte in either copy or in manifest.json
    shows as a disagreement."""
    return {key: source[key] for key in SOURCE_COPY_KEYS}


def _write_weights(writer: PackageWriter, model: str, graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]],
                   images: Mapping[str, Any], index: Mapping[str, Any], with_hex: bool) -> Dict[str, Any]:
    """Weight files of one model and its block of ``weights_manifest.json``."""

    def with_files(stem: str, data: bytes, role: str, widths: Sequence[int]) -> Dict[str, Any]:
        record = writer.write(f"weights/{model}.{stem}.bin", data, role, model)
        block: Dict[str, Any] = {"file": record["path"], "bytes": record["bytes"], "sha256": record["sha256"]}
        for width in widths if with_hex else ():
            if len(data) % (width // 8):
                raise HandoffError(f"HEX_ALIGNMENT {model} {stem} {width}")
            hex_record = writer.write(f"weights/{model}.{stem}.hex{width}", hex_text(data, width).encode("ascii"),
                                      f"weights_hex{width}", model)
            block[f"hex{width}"] = {"file": hex_record["path"], "bytes": hex_record["bytes"],
                                    "sha256": hex_record["sha256"]}
        return block

    block: Dict[str, Any] = {"graph_sha256": graph_sha256(graph),
                             "rows192": with_files("rows192", images["rows192"], "weights_rows192", (32, 256)),
                             "params_g12": with_files("params_g12", images["params_g12"], "weights_params_g12", (32,)),
                             "lif_cfg2944": None}
    if images["lif_cfg"] is not None:
        block["lif_cfg2944"] = with_files("lif_cfg2944", images["lif_cfg"], "weights_lif_cfg", ())
        if with_hex:
            record = writer.write(f"weights/{model}.lif_cfg2944.hex2944", hex_text(images["lif_cfg"], 2944).encode("ascii"),
                                  "weights_hex2944", model)
            block["lif_cfg2944"]["hex2944"] = {"file": record["path"], "bytes": record["bytes"], "sha256": record["sha256"]}
    block["rows192"]["rows"] = sum(r["rows"] for r in images["rows192_layers"])
    block["layers"] = weights_layer_rows(graph, layers, images, index)
    return block


def weights_layer_rows(graph: Mapping[str, Any], layers: Mapping[str, Mapping[str, np.ndarray]], images: Mapping[str, Any],
                       index: Mapping[str, Any]) -> List[Dict[str, Any]]:
    """The per-layer index of ``weights_manifest.json`` (offsets, rows, hashes, the contract tensors it unpacks to)."""
    entries = {entry["name"]: entry for entry in index["entries"]}
    layer_rows = []
    params_by_layer = {row["layer"]: row for row in images["params_g12_layers"]}
    for row in images["rows192_layers"]:
        node = graph["layers"][row["index"]]
        record = params_by_layer[row["layer"]]
        layer_rows.append({
            "index": row["index"], "name": row["layer"], "op": node["op"], "cout": row["cout"], "terms": row["terms"],
            "depthwise": node["groups"] > 1, "has_bias": bool(node["bias"]), "requant": bool(node["requant"]),
            "relu": node["activation"] == "relu",
            "rows192": {"offset_bytes": row["offset_bytes"], "rows": row["rows"], "G": row["G"], "K": row["K"],
                        "nbytes": row["nbytes"], "words32": 48 * row["rows"], "beats256": 6 * row["rows"],
                        "sha256": row["sha256"],
                        "unpack": "weights[o][t] = rows[(o//12)*K + t//16][o%12][t%16]"},
            "params_g12": {"offset_bytes": record["offset_bytes"], "groups": record["groups"], "nbytes": record["nbytes"],
                           "sha256": record["sha256"]},
            "contract": {field: {"tensor": entries[f"{row['layer']}.{field}"]["name"],
                                 "shape": entries[f"{row['layer']}.{field}"]["shape"],
                                 "sha256": entries[f"{row['layer']}.{field}"]["sha256"]}
                         for field in sorted(layers[row["layer"]])}})
    return layer_rows


def _golden_for_model(writer: PackageWriter, model: str, graph: Mapping[str, Any],
                      layers: Mapping[str, Mapping[str, np.ndarray]], images: Mapping[str, Any], bundle_dir: Path,
                      golden: Mapping[str, Any], accumulators: bool, slice_jobs: bool
                      ) -> Tuple[Dict[str, Any], List[Dict[str, Any]], List[Tuple[str, bytes]], List[Dict[str, Any]]]:
    """Run the two cold cases (and the warm frame of a stateful graph) with the integer executor on the bundle's golden
    inputs, check heads / state / input against the bundle's own golden files, write every golden file and the slice-job
    samples. Returns (model block of golden_manifest, golden file entries, slice-job files, slice-job entries)."""
    executor = ib.IntegerExecutor(graph, layers)
    shape = tuple(graph["input"]["shape_chw"])
    if list(shape) != golden["input_shape_chw"] or len(golden["cases"]) < len(CASES):
        raise HandoffError(f"GOLDEN_INDEX_SHAPE {model}")
    roles = {"input": "golden_input", "node_output": "golden_node", "accumulator": "golden_acc", "state_in": "golden_state",
             "state_out": "golden_state"}
    entries_out: List[Dict[str, Any]] = []
    per_case_stats, cold_results, head_hashes = [], {}, {}
    slice_files: List[Tuple[str, bytes]] = []
    slice_entries: List[Dict[str, Any]] = []

    def emit(files: Sequence[Tuple[str, bytes, Dict[str, Any]]]) -> None:
        for path, data, meta in files:
            record = writer.write(path, data, roles[meta["kind"]], model)
            entries_out.append(dict(meta, path=path, bytes=record["bytes"], sha256=record["sha256"]))

    for number, case in enumerate(CASES):
        entry = golden["cases"][number]
        codes = np.frombuffer(_read_checked(bundle_dir, entry["input"], f"{model} {case} input"),
                              dtype=np.int8).reshape(shape)
        result = executor.forward(codes, trace=True)
        for head in graph["outputs"]:
            raw = _read_checked(bundle_dir, entry[head["id"]], f"{model} {case} {head['id']}")
            if le_bytes(result["heads"][head["id"]]) != raw:
                raise HandoffError(f"GOLDEN_HEAD_MISMATCH {model} {case} {head['id']}")
            head_hashes.setdefault(head["id"], {})[case] = entry[head["id"]]["sha256"]
        if result["state"] is not None:
            if le_bytes(result["state"]) != _read_checked(bundle_dir, entry["p4_state"], f"{model} {case} state"):
                raise HandoffError(f"GOLDEN_STATE_MISMATCH {model} {case}")
        files = frame_files(model, graph, case, case, codes, result, accumulators)
        if number == 0 and slice_jobs:
            paths = {graph["input"]["id"]: f"golden/{model}/{case}/input.s8"}
            acc_paths: Dict[str, str] = {}
            for path, _, meta in files:
                if meta["kind"] == "node_output":
                    paths[graph["layers"][meta["index"]]["output"]] = path
                elif meta["kind"] == "accumulator":
                    acc_paths[graph["layers"][meta["index"]]["output"]] = path
            slice_files, slice_entries = build_slice_samples(model, graph, layers, images, result, codes, paths, acc_paths)
        emit(files)
        per_case_stats.append(case_stats(graph, layers, codes, result))
        cold_results[case] = (codes, result)
    model_block: Dict[str, Any] = {
        "graph_sha256": graph_sha256(graph), "cold_start": golden["cold_start"],
        "input": {"shape_chw": list(shape), "dtype": "|i1"},
        "heads": {head["id"]: {"node": next(n["name"] for n in graph["layers"] if n["output"] == head["id"]),
                               "shape_chw": list(head["shape_chw"]), "dtype": tensor_dtype(head["bits"]),
                               "bundle_golden_sha256": head_hashes[head["id"]]} for head in graph["outputs"]},
        "coverage": merge_case_stats(per_case_stats, graph, layers)}
    if executor.has_state:
        _, first = cold_results[CASES[0]]
        codes1, second = cold_results[CASES[1]]
        warm = executor.forward(codes1, old_state=first["state"], trace=True)
        emit(frame_files(model, graph, "warm_chain/frame1", "warm_frame1", None, warm, accumulators,
                         state_in=first["state"]))
        differs = warm_differs(graph, warm, second)
        base = f"golden/{model}"
        chain = {"schema": SCHEMA_CHAIN, "version": VERSION, "scope": SCOPE, "production_export": False, "model": model,
                 "description": "frame 0 = case00 (cold start, state not valid); frame 1 = the input of case01 with the "
                                "state_out of frame 0 as old state (state valid). Frame 0 is case00 itself; frame 1's input "
                                "is referenced, not copied.",
                 "frames": [{"frame": 0, "input": f"{base}/case00/input.s8", "state_valid": False, "state_in": None,
                             "state_out": f"{base}/case00/state_out.s16", "dir": f"{base}/case00"},
                            {"frame": 1, "input": f"{base}/case01/input.s8", "state_valid": True,
                             "state_in": f"{base}/warm_chain/frame1/state_in.s16",
                             "state_out": f"{base}/warm_chain/frame1/state_out.s16", "dir": f"{base}/warm_chain/frame1"}],
                 "spike_count": {"cold_case01": per_case_stats[1]["spike_count"], "warm_frame1": int(warm["stats"]["spike_count"])},
                 "warm_state_saturated_cells": int(warm["stats"]["state_saturated_cells"]),
                 "differs_from_cold_case01": differs}
        record = writer.write_json(f"{base}/warm_chain/chain.json", chain, "golden_manifest", model)
        entries_out.append({"model": model, "case": "warm_chain", "node": None, "index": -1, "kind": "chain",
                            "shape_chw": None, "dtype": None, "path": record["path"], "bytes": record["bytes"],
                            "sha256": record["sha256"]})
        model_block["warm_chain"] = {"chain": record["path"], "spike_count": chain["spike_count"],
                                     "differs_from_cold_case01": differs}
    return model_block, entries_out, slice_files, slice_entries


SLICE_RECIPE = [
    "A sample = one `first` or `last` job position (pixel_first, n_pix, group) of a dense conv node; its `files` list holds "
    "one CSR trace per chunk of up to 4 reduction blocks.",
    "Replay: every trace is self-contained (CTRL.ENABLE, WEIGHT, BIAS/RQ_M/RQ_SH, SRC, ST_CFG, JOB_SUBMIT, WAIT, expected "
    "RESULT words `E`, W1C IRQ_STATUS[0]).",
    "Combine per pixel p (pix = pixel_first + p, y = pix // OW, x = pix % OW) and lane l (channel 12*group + l, l < live_lanes): "
    "total = sum over chunks of the S32 ACC word l; any FLAGS_A mac_error bit set -> drop the frame.",
    "Compare: total == golden accumulator [channel, y, x] (acc_file); raw head: node output == total; requant and one chunk: "
    "RQ8 byte of lane l == node output [channel, y, x] (output_file); requant and several chunks: "
    "clamp(rne(total*M[channel], SH[channel]), relu ? 0 : -128, 127) == node output.",
    "Input of the node = input_file (the previous node's golden output or the model input), CHW, one byte per element "
    "(S1 spikes as 0/1)."]


def check_output_dir(bundle_dir: Path, out_dir: Path) -> None:
    """The package goes into a new or empty directory outside the bundle (never overwrites, never writes into the bundle)."""
    bundle_real, out_real = bundle_dir.resolve(), out_dir.resolve()
    if out_real == bundle_real or bundle_real in out_real.parents:
        raise UsageError("OUT_INSIDE_BUNDLE: refusing to write inside the bundle directory")
    if out_dir.exists() and (not out_dir.is_dir() or any(out_dir.iterdir())):
        raise FileExistsError(f"Refusing to write into a non-empty path: {out_dir}")


def build_package(bundle_dir: Any, out_dir: Any, neural_mhz: int = 50, accumulators: bool = True, with_hex: bool = True,
                  slice_jobs: bool = True) -> Dict[str, Any]:
    """Build the handoff package from a bundle directory (read-only) into a new directory. Returns a summary
    (file count, bytes, manifest sha256). On any failure the files this call created are removed again."""
    bundle_dir, out_dir = Path(bundle_dir), Path(out_dir)
    if not bundle_dir.is_dir():
        raise UsageError("BUNDLE_DIR not found")
    check_output_dir(bundle_dir, out_dir)
    assumptions = merged_assumptions({"neural_mhz": neural_mhz})
    try:
        bundle_bin = (bundle_dir / ib.BUNDLE_FILE).read_bytes()
        raw_manifest = (bundle_dir / ib.MANIFEST_FILE).read_bytes()
        parsed = ib.read_bundle(bundle_dir)
        bundle_manifest = json.loads(raw_manifest)
        sections = {entry["name"]: entry for entry in bundle_manifest["sections"]}
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise UsageError("BUNDLE unreadable or malformed: " + type(error).__name__) from error
    golden_index = read_golden_index(bundle_dir)
    writer = PackageWriter(out_dir)
    try:
        return _build_package(writer, bundle_dir, parsed, bundle_bin, raw_manifest, sections, golden_index, assumptions,
                              accumulators, with_hex, slice_jobs)
    except BaseException:
        writer.cleanup()
        raise


def _build_package(writer: PackageWriter, bundle_dir: Path, parsed: Mapping[str, Any], bundle_bin: bytes,
                   raw_manifest: bytes, sections: Mapping[str, Any], golden_index: Mapping[str, Any],
                   assumptions: Mapping[str, Any], accumulators: bool, with_hex: bool, slice_jobs: bool) -> Dict[str, Any]:
    programs: Dict[str, Dict[str, Any]] = {}
    weights_models: Dict[str, Any] = {}
    golden_models: Dict[str, Any] = {}
    golden_entries: List[Dict[str, Any]] = []
    slice_models: Dict[str, Any] = {}
    slice_count = 0
    bundle_sha = sha256_hex(bundle_bin)
    for model, content in parsed.items():
        graph, layers, index = content["graph"], content["layers"], content["index"]
        for part in ib.SECTION_PARTS:
            section = sections[f"{model}/{part}"]
            data = bundle_bin[section["offset"]:section["offset"] + section["nbytes"]]
            if sha256_hex(data) != section["sha256"]:
                raise HandoffError(f"CONTRACT_SECTION_SHA256 {model}/{part}")
            writer.write(f"contract/{model}/{part}", data, "contract", model)
        params_section = sections[f"{model}/params.bin"]
        images = build_weight_images(graph, layers)
        weights_models[model] = _write_weights(writer, model, graph, layers, images, index, with_hex)
        source = {"bundle_bin_sha256": bundle_sha,
                  "params_bin": {"offset": params_section["offset"], "nbytes": params_section["nbytes"],
                                 "sha256": params_section["sha256"], "hex_word_index": params_section["offset"] // 4}}
        programs[model] = build_layer_program(model, graph, layers, index, images, source, assumptions)
        writer.write_json(f"layer_program_{model}.json", programs[model], "layer_program", model)
        if model not in golden_index["models"]:
            raise UsageError(f"GOLDEN_INDEX has no model {model}")
        block, entries, slice_texts, sample_entries = _golden_for_model(
            writer, model, graph, layers, images, bundle_dir, golden_index["models"][model], accumulators, slice_jobs)
        golden_models[model] = block
        golden_entries.extend(entries)
        if slice_jobs:
            for path, data in slice_texts:
                writer.write(path, data, "slice_job", model)
            slice_models[model] = {"samples": sample_entries}
            slice_count += len(slice_texts)
    golden_entries.sort(key=lambda e: e["path"])
    source = {"bundle_bin_sha256": bundle_sha, "bundle_bin_bytes": len(bundle_bin),
              "bundle_manifest_sha256": sha256_hex(raw_manifest), "golden_index_sha256": golden_index["sha256"],
              "graphs": {model: graph_sha256(content["graph"]) for model, content in parsed.items()},
              "snapshot_commit": HARDWARE_SNAPSHOT_COMMIT}
    writer.write_json("golden/golden_manifest.json", {
        "schema": SCHEMA_GOLDEN, "version": VERSION, "scope": SCOPE, "production_export": False, "gates": dict(GATES),
        "source": source_copy(source), "cases": list(CASES), "accumulators": accumulators,
        "kinds": ["input", "node_output", "accumulator", "state_in", "state_out", "chain"],
        "note": "input.s8 files are crops of real images (internal validation split, first two samples per model, cold start): "
                "use them as numeric arrays only",
        "models": golden_models, "files": golden_entries}, "golden_manifest")
    writer.write_json("weights/weights_manifest.json", {
        "schema": SCHEMA_WEIGHTS, "version": VERSION, "scope": SCOPE, "production_export": False, "gates": dict(GATES),
        "source": source_copy(source), "layouts": LAYOUT_NOTES, "hex_rule": HEX_RULE, "hex": with_hex, "models": weights_models}, "weights_manifest")
    if slice_jobs:
        writer.write_json("slice_jobs/slice_jobs_manifest.json", {
            "schema": SCHEMA_SLICEJOBS, "version": VERSION, "scope": SCOPE, "production_export": False,
            "gates": dict(GATES), "engine_base": f"0x{ENGINE_BASE:08X}", "case": "case00", "recipe": SLICE_RECIPE,
            "text_format": {"comment": "#", "write": "W <offset 8 hex> <value 8 hex>", "wait": "WAIT",
                            "expect": "E <offset 8 hex> <value 8 hex>"},
            "models": slice_models, "files": slice_count}, "slice_jobs_manifest")
    context = {"programs": programs, "golden": golden_models, "weights": weights_models, "slice_models": slice_models,
               "bundle_bin_bytes": len(bundle_bin), "bundle_bin_sha256": bundle_sha,
               "accumulators": accumulators, "hex": with_hex, "slice_jobs": slice_jobs,
               "neural_mhz": assumptions["neural_mhz"], "records": writer.records,
               "acc_bytes": sum(r["bytes"] for r in writer.records if r["role"] == "golden_acc")}
    writer.write(README_NAME, build_readme(context).encode("utf-8"), "readme")
    manifest = {
        "schema": SCHEMA_MANIFEST, "version": VERSION, "scope": SCOPE, "production_export": False, "gates": dict(GATES),
        "generator": dict(GENERATOR),
        "source": source,
        "options": {"accumulators": accumulators, "hex": with_hex, "slice_jobs": slice_jobs,
                    "neural_mhz": assumptions["neural_mhz"]},
        "conventions": conventions_block(),
        "files": sorted(writer.records, key=lambda r: r["path"])}
    record = writer.write_json(MANIFEST_NAME, manifest, "manifest")
    writer.records.remove(record)                     # the manifest cannot list itself
    return {"files": len(writer.records) + 1, "bytes": writer.bytes_written, "manifest_sha256": record["sha256"],
            "package_bytes_without_manifest": writer.bytes_written - record["bytes"]}



# ---------------------------------------------------------------------------------------------------------- README
MODEL_NAMES = ("coarse", "plate", "ocr", "helmet")
OPTIONAL_README_KEYS = ("lif_graph", "lif_m", "lif_sh", "lif_thr", "lif_identity", "lif_vectors", "lif_cycles", "lif_cpv",
                        "add_channels", "add_total", "up_total", "warm_spikes", "cold_spikes", "warm_changed", "ex_terms",
                        "ex_k", "ex_g", "ex_p", "ex_pg", "ex_jobs", "ex_cfg", "ex_cycles", "ex_words", "ex_cin", "ex_cout",
                        "ex_h", "ex_w", "ocr_ctx_g", "ocr_ctx_k", "ocr_ctx_rows", "ocr_ctx_bytes")
_PLACEHOLDER = re.compile(r"%%([A-Za-z0-9_.]+)(?::(\d+))?%%")


def render_template(template: str, values: Mapping[str, Any]) -> str:
    """Fill ``%%key%%`` (str as is, int with Vietnamese thousands dots) and ``%%key:N%%`` (float with N decimals and a
    decimal comma). A key of a model that is not in the bundle (``coarse.*`` ...) renders ``n/a``; any other unknown key, a
    float without ``:N`` or a leftover ``%%`` is a template bug and raises."""
    def fill(match: "re.Match[str]") -> str:
        key, decimals = match.group(1), match.group(2)
        if key not in values:
            if key.split(".")[0] in MODEL_NAMES:
                return "n/a"
            raise KeyError("README placeholder not defined: " + key)
        value = values[key]
        if value is None:
            return "n/a"
        if isinstance(value, bool) or isinstance(value, str):
            return str(value)
        if isinstance(value, int):
            return vi_int(value) if decimals is None else vi_float(value, int(decimals))
        if isinstance(value, float):
            if decimals is None:
                raise KeyError("README float placeholder needs :N " + key)
            return vi_float(value, int(decimals))
        raise KeyError("README placeholder type " + key)

    text = _PLACEHOLDER.sub(fill, template)
    if "%%" in text:
        raise KeyError("README leftover placeholder marker")
    return text


def _share(part: float, total: float) -> int:
    return int(round(100.0 * part / total))


def _cpu_breakdown(program: Mapping[str, Any]) -> str:
    labels = {"cpu_depthwise": "DW", "cpu_add_requant": "ADD", "cpu_upsample": "upsample", "cpu_lif": "LIF"}
    counts: Dict[str, int] = {}
    for node in program["nodes"]:
        minimal = node["executes_on"]["minimal_slice_demo"]
        if minimal["unit"] != "cpu":
            continue
        label = labels.get(minimal["mode"]) or ("mean2" if node["op"] == "height_mean_fixed2" else "mean 6x6")
        counts[label] = counts.get(label, 0) + 1
    order = ["DW", "ADD", "upsample", "LIF", "mean2", "mean 6x6"]
    return ", ".join(f"{counts[label]} {label}" for label in order if label in counts)


def _full_engine_text(program: Mapping[str, Any]) -> str:
    counts = program["summary"]["full_engine"]["status_counts"]
    nodes = program["nodes"]
    conv = sum(1 for n in nodes if n["op"] in CONV_OPS)
    lif = sum(1 for n in nodes if n["op"] == "recurrent_lif")
    native = counts["native"] + counts["native_needs_repack"]
    text = f"{native} native ({conv} conv" + (" + LIF" if lif else "")
    if counts["native_needs_repack"]:
        text += f"; {counts['native_needs_repack']} conv S1 cần chuyển bit [SUY]"
    text += ")"
    for key, label in (("outside_schema", "ngoài schema"), ("no_rtl", "không RTL"), ("no_frontend", "không frontend"),
                       ("unlinked", "chưa nối")):
        if counts[key]:
            kinds = sorted({n["executes_on"]["full_engine"]["kind"] for n in nodes
                            if n["executes_on"]["full_engine"]["status"] == key})
            names = {"ADD": "ADD", "UPSAMPLE": "upsample", "MEAN2": "mean2", "MEAN36": "mean 6x6", "LIF": "LIF"}
            text += f", {counts[key]} {'/'.join(names.get(k, k) for k in kinds)} {label}"
    return text


def _range_text(values: Sequence[int]) -> str:
    low, high = min(values), max(values)
    return str(low) if low == high else f"{low}-{high}"


def readme_values(context: Mapping[str, Any]) -> Dict[str, Any]:
    """Every number of the README, taken from the layer programs, the golden and weights manifests and the file list."""
    programs, golden, weights = context["programs"], context["golden"], context["weights"]
    values: Dict[str, Any] = {"bundle_bytes": context["bundle_bin_bytes"], "bundle_sha": context["bundle_bin_sha256"],
                              "snapshot": HARDWARE_SNAPSHOT_COMMIT, "neural_mhz": context["neural_mhz"]}
    values["options_line"] = ("accumulators={} hex={} slice_jobs={} neural_mhz={}".format(
        "có" if context["accumulators"] else "không (--no-acc)", "có" if context["hex"] else "không (--no-hex)",
        "có" if context["slice_jobs"] else "không (--no-slice-jobs)", context["neural_mhz"]))
    order = [m for m in MODEL_NAMES if m in programs] + sorted(m for m in programs if m not in MODEL_NAMES)
    first = programs[order[0]]
    assume = first["summary"]["minimal_slice_demo"]["estimate"]["assumptions"]
    cycles = assume["ahb_cycles_per_access"]
    values.update({"ahb_cycles_100": cycles["100"], "ahb_cycles_50": cycles["50"],
                   "ahb_mbps_100": 4.0 * assume["ahb_mhz"] / cycles["100"],
                   "ahb_mbps_50": 4.0 * assume["ahb_mhz"] / cycles["50"], "cpu_mhz": assume["cpu_mhz"],
                   "c_mac": int(assume["c_mac"]) if float(assume["c_mac"]).is_integer() else assume["c_mac"]})
    shares, breakevens = [], []
    conv_layers = 0
    acc_obs, l1_bits, rows_total = [], [], 0
    fit_parts = []
    for model in order:
        program = programs[model]
        s = program["summary"]
        est = s["minimal_slice_demo"]["estimate"]
        bd, total = est["breakdown_seconds"], est["seconds_per_unit"]
        mem, full = s["activation_memory"], s["full_engine"]
        cpu_share = bd["cpu_nodes"] + bd["cpu_post"] + bd["gather_excess"]
        shares.append(_share(bd["bus"], total))
        if est["breakeven_cpu_cycles_per_mac"] is not None:
            breakevens.append(est["breakeven_cpu_cycles_per_mac"])
        wi = est["what_if"]
        rows = weights[model]["rows192"]
        cov = golden[model]["coverage"]
        acc_obs.append(cov["acc_bits_observed_max"])
        l1_bits.append(cov["acc_bits_l1_bound_max"])
        conv_layers += sum(1 for n in program["nodes"] if n["op"] in CONV_OPS)
        rows_total += sum(r["rows192"]["rows"] for r in weights[model]["layers"])
        head_bytes = sum(o["bytes"] for o in program["outputs"])
        upsample_bytes = sum(n["output_bytes"] for n in program["nodes"] if n["op"] == "nearest_upsample2x")
        max_rows = max((l["rows192"]["rows"] for l in weights[model]["layers"]), default=0)
        fits = mem["fits"]
        fit_parts.append((model, fits["dlm_minus_8KiB_stack"]["fits"], fits["dlm_plus_ilm"]["fits"]))
        values.update({
            f"{model}.graph_id": program["graph_id"], f"{model}.nodes": s["nodes"],
            f"{model}.slice_nodes": s["minimal_slice_demo"]["slice_nodes"], f"{model}.cpu_nodes": s["minimal_slice_demo"]["cpu_nodes"],
            f"{model}.cpu_breakdown": _cpu_breakdown(program), f"{model}.full_text": _full_engine_text(program),
            f"{model}.fps": est["fps_upper_bound"], f"{model}.cpu_fps": est["cpu_only_baseline"]["fps"],
            f"{model}.breakeven": est["breakeven_cpu_cycles_per_mac"] or 0.0,
            f"{model}.share": "{} / {} / {} %".format(_share(bd["bus"], total), _share(bd["engine"], total),
                                                     _share(cpu_share, total)),
            f"{model}.bus_free": wi["bus_free_fps"], f"{model}.no_reuse": wi["no_weight_reuse_fps"],
            f"{model}.plus8": wi["extra_ahb_cycles_8_fps"], f"{model}.n25": wi["neural_25_fps"], f"{model}.n100": wi["neural_100_fps"],
            f"{model}.full_ms": full["ideal_ms"]["50"], f"{model}.macs": s["macs"], f"{model}.ac": s["accumulates_s1"],
            f"{model}.macs_text": vi_int(s["macs"]) + (f" (+{vi_int(s['accumulates_s1'])})" if s["accumulates_s1"] else ""),
            f"{model}.weights": s["weights"], f"{model}.biases": s["biases"], f"{model}.peak": mem["peak_live_bytes"],
            f"{model}.peak_node": mem["peak_live_node"], f"{model}.input_bytes": mem["input_bytes"],
            f"{model}.state": mem["persistent_state_bytes"], f"{model}.jobs": est["jobs"],
            f"{model}.accesses_m": est["bus_accesses"] / 1e6, f"{model}.rows_bytes": rows["bytes"],
            f"{model}.rows": rows["rows"], f"{model}.max_rows": max_rows, f"{model}.max_rows_bytes": max_rows * ROW_BYTES,
            f"{model}.rows_sha": rows["sha256"], f"{model}.commands": full["commands"],
            f"{model}.ideal_cycles": full["ideal_issue_cycles"], f"{model}.head_bytes": head_bytes,
            f"{model}.upsample_bytes": upsample_bytes,
            f"{model}.conv_clamp_total": cov["s8_conv_clamp_events"]["total"],
            f"{model}.conv_clamp_nodes": cov["s8_conv_clamp_events"]["nodes_with_events"],
            f"{model}.add_sat_total": cov["s8_add_saturation_events"]["total"],
            f"{model}.add_sat_nodes": cov["s8_add_saturation_events"]["nodes_with_events"],
            f"{model}.state_sat": cov["state_saturated_cells"],
            f"{model}.dw": sum(1 for n in program["nodes"] if n["class"] == "depthwise_3x3"),
            f"{model}.split_layers": sum(1 for n in program["nodes"] if n["executes_on"]["minimal_slice_demo"].get(
                "slice", {}).get("split_k")),
            f"{model}.max_terms": max((n["geometry"]["terms"] for n in program["nodes"] if "geometry" in n), default=0)})
    values["result_words"] = len(RESULT_WORD_INDEXES)
    values.update({"bus_range": _range_text(shares), "be_min": min(breakevens or [0.0]), "be_max": max(breakevens or [0.0]),
                   "acc_obs_range": _range_text(acc_obs), "l1_range": _range_text(l1_bits), "conv_layers": conv_layers,
                   "rows_total_mb": rows_total * ROW_BYTES / 1e6, "bank_bytes": 512 * ROW_BYTES,
                   "dlm_bytes": DLM_BYTES, "dlm_usable": DLM_BYTES - STACK_BYTES})
    # fit sentence of item 4
    pieces = []
    for model, in_dlm, in_both in fit_parts:
        label = {"ocr": "OCR"}.get(model, model)
        pieces.append(f"{label} vừa DLM nếu không còn gì khác" if in_dlm else
                      (f"{label} chỉ vừa nếu dùng cả ILM" if in_both else f"{label} không vừa cả DLM + ILM"))
    values["fit_sentence"] = "; ".join(pieces)
    # LIF
    lif_program = next((programs[m] for m in order if programs[m]["state"] is not None), None)
    if lif_program is not None:
        lif = next(n for n in lif_program["nodes"] if n["op"] == "recurrent_lif")
        quant = lif["quant"]
        def span(info: Mapping[str, Any]) -> str:
            low, high = info["range"]
            return str(low) if low == high else f"{low}..{high}"
        values.update({"lif_m": span(quant["current_multiplier"]), "lif_sh": span(quant["current_shift"]),
                       "lif_thr": span(quant["threshold"]),
                       "lif_identity": " (cấp dòng đồng nhất)" if quant["identity_current"] else "",
                       "lif_graph": lif_program["graph_id"]})
        full = lif_program["summary"]["full_engine"]
        values.update({"lif_vectors": full.get("lif_vectors_per_frame", 0), "lif_cycles": full.get("lif_min_cycles_per_frame", 0),
                       "lif_cpv": full.get("lif_min_cycles_per_vector", 0)})
        add_channels: List[int] = []
        for node in lif_program["nodes"]:
            if node["op"] == "add_requant_align" and node["out_shape_chw"][0] not in add_channels:
                add_channels.append(node["out_shape_chw"][0])
        values["add_channels"] = "/".join(str(c) for c in add_channels)
        values["add_total"] = sum(1 for n in lif_program["nodes"] if n["op"] == "add_requant_align")
        values["up_total"] = sum(1 for n in lif_program["nodes"] if n["op"] == "nearest_upsample2x")
        model = lif_program["model"]
        chain = golden[model].get("warm_chain")
        if chain:
            flags = chain["differs_from_cold_case01"]
            tensors = [n["output"] for n in lif_program["nodes"]]           # every node output, execution order
            changed = [name for name in tensors if flags.get(name)]
            listing = ", ".join(f"`{name}`" for name in changed) or "không có"
            text = (f"{vi_int(len(changed))} trong {vi_int(len(tensors))} tensor node đổi: {listing}"
                    + ("; state P4 đổi" if flags.get("state") else "; state P4 không đổi"))
            values.update({"warm_spikes": chain["spike_count"]["warm_frame1"], "cold_spikes": chain["spike_count"]["cold_case01"],
                           "warm_changed": text})
    # slice samples
    models = context["slice_models"]
    if context["slice_jobs"]:
        values["slice_nodes_total"] = sum(len({e["node_index"] for e in m["samples"]}) for m in models.values())
        values["slice_samples"] = sum(len(m["samples"]) for m in models.values())
        values["slice_files"] = sum(len(e["files"]) for m in models.values() for e in m["samples"])
    else:
        values.update({"slice_nodes_total": "n/a (--no-slice-jobs)", "slice_samples": "n/a", "slice_files": "n/a"})
    # example of section 7.8
    helmet = programs.get("helmet")
    example = next((n for n in (helmet["nodes"] if helmet else []) if n["name"] == "b2_pw"), None)
    if example is not None:
        sl = example["executes_on"]["minimal_slice_demo"]["slice"]
        values.update({"ex_terms": sl["terms"], "ex_k": sl["k_blocks"], "ex_g": sl["out_groups12"], "ex_p": sl["pixels"],
                       "ex_pg": sl["pixel_groups8"], "ex_jobs": sl["jobs"], "ex_cfg": sl["st_cfg_full_job"],
                       "ex_cycles": sl["engine_cycles_full_job"],
                       "ex_words": 48 * sl["chunk_blocks"][0], "ex_cin": example["in_shape_chw"][0],
                       "ex_cout": example["out_shape_chw"][0], "ex_h": example["out_shape_chw"][1],
                       "ex_w": example["out_shape_chw"][2]})
    ocr = programs.get("ocr")
    ctx_node = next((n for n in (ocr["nodes"] if ocr else []) if n["class"] == "dense_1x5_context"), None)
    if ctx_node is not None:
        plan = ctx_node["executes_on"]["full_engine"]["command_plan"]
        values.update({"ocr_ctx_g": plan["G"], "ocr_ctx_k": plan["K"], "ocr_ctx_rows": plan["weight_rows"],
                       "ocr_ctx_bytes": plan["weight_rows"] * ROW_BYTES})
    # package size
    records = context["records"]
    others = sum(r["bytes"] for r in records)
    acc_bytes = context["acc_bytes"]
    values.update({"package_mb": others / 1e6, "package_files": len(records) + 2, "acc_mb": acc_bytes / 1e6,
                   "noacc_mb": (others - acc_bytes) / 1e6})
    for key in OPTIONAL_README_KEYS:                       # facts of a model that this bundle does not have
        values.setdefault(key, "n/a")
    return values


# Section 12 rows (README, short file names as in the design): id, source text, certainty label key.
EVIDENCE_ROWS_VI = (
    ("E01", "`hardware/fpga/soc/ENGINE_CSR_V0.md:25-47` (bản đồ CSR)"),
    ("E02", "`ENGINE_CSR_V0.md:45`; `rtl/eits_engine_top.v:269-281,299-312` (SRC, phát chung)"),
    ("E03", "`ENGINE_CSR_V0.md:46`; `eits_engine_top.v:128-134,282-294` (WEIGHT)"),
    ("E04", "`ENGINE_CSR_V0.md:49-65` (RESULT, số học)"),
    ("E05", "`ENGINE_CSR_V0.md:37,40` (N <= 8, K <= 4)"),
    ("E06", "`eits_engine_top.v:180-194,370-394` (cửa sổ không reset; `ENGINE_CSR_V0.md:68` nói khác)"),
    ("E07", "`ENGINE_CSR_V0.md:120` (548 chu kỳ N=8, K=4); công thức `4+N(48+5K)`"),
    ("E08", "`ENGINE_CSR_V0.md:20,121`; 12/17 chu kỳ AHB mỗi từ"),
    ("E09", "`eits_soc_top.v:133-138`; `eits_soc_top_v1.v:161-166`; `eits_soc_top_v2.v:206-211`; `V2_ARCH.md:37`; `STATUS_20261107.md:55`"),
    ("E10", "`firmware/target/ae350_smoke/bsp/ae350_soc.h:22-31`; `bsp/link.ld:4-5,18-23`"),
    ("E11", "`hardware/fpga/rtl/eits_weight_bank.v:16-26`; `docs/Specification.md:824`"),
    ("E12", "`eits_weight_bank.v:51-55`; `Specification.md:819`"),
    ("E13", "`eits_conv_tile_controller.v:263-266,287-294,310-346,549,603-605`"),
    ("E14", "`eits_weight_bank.v:19`; `eits_conv_tile_controller.v:263-266`"),
    ("E15", "`eits_dw_row_formatter.v:473-474`; `eits_stem_row_formatter.v:17-18`; `eits_ocr_chunk_formatter.v:16-17`"),
    ("E16", "`eits_lif_serial_join.v:284-290,484-498`"),
    ("E17", "`eits_add_pair_controller.v:269-283`"),
    ("E18", "không có module upsample trong `hardware/fpga/rtl`"),
    ("E19", "`eits_mean96_service_frontend.v:3`"),
    ("E20", "`software/ml/integer_ops.py`; `Specification.md:836-845`"),
    ("E21", "`Specification.md:230-238` (kho)"),
    ("E22", "`STATUS_20261107.md:17,47`; `Specification.md:981-982` (nhịp)"),
    ("E23", "`STATUS_20261107.md:9,52-55,67` (chưa chạy board)"),
    ("E24", "`Specification.md:953-958` (chia HOST/engine/CPU)"),
    ("E25", "`Specification.md:909-912` (hệ số slot)"),
    ("E26", "`Specification.md:939-940`; `V2_ARCH.md:32,51` (DDR3)"))


def evidence_table_vi() -> str:
    lines = ["| Id | Nguồn | Nhãn |", "|---|---|---|"]
    for key, source in EVIDENCE_ROWS_VI:
        lines.append(f"| {key} | {source} | {CERTAINTY_VI[EVIDENCE[key][1]]}" + " |")
    return "\n".join(lines)


README_TEMPLATE_VI = r'''# Gói bàn giao phần mềm cho phiên HARDWARE: `hw_handoff_v1` (08/11/2026)

Sinh bởi `software/public_data/hw_handoff.py` (xem §11) từ bundle INT8 `bundle_b11_v2` (`bundle.bin` %%bundle_bytes%% byte, SHA-256 `%%bundle_sha%%`). Mục tiêu: HARDWARE đi thẳng vào RTL mà không phải tự suy ra đồ thị, bố cục trọng số, thứ tự rút gọn hay vector kiểm.

- **Phạm vi:** `CANDIDATE_UNQUALIFIED`, `production_export: false`, B09 HOLD, B11 OPEN. Đây là bằng chứng phát triển để dựng và kiểm RTL, không phải xuất khẩu sản xuất, không phải số liệu chất lượng. Chưa có gì chạy trên board (`hardware/fpga/soc/STATUS_20261107.md:9,52`).
- **Nhãn:** [NÊU] = có trong mã hoặc tài liệu, kèm file:dòng. [SUY] = suy từ mã, chưa có câu nào nêu. [ƯL] = ước lượng, không phải số đo.
- **Nguồn phần cứng:** commit `%%snapshot%%`, đọc bằng `git show`. HARDWARE đang sửa `hardware/` và `firmware/`: nếu HEAD đã khác, kiểm lại các dòng trích dẫn trước khi dựa vào chúng.
- **Dữ liệu ảnh thật:** `golden/**/input.s8` là crop ảnh thật (tập internal_validation, 2 mẫu đầu mỗi mô hình, khởi động lạnh). Chỉ dùng như mảng số: không dựng lại thành ảnh, không in ra.
- **Tùy chọn build của gói này:** %%options_line%%.

## 1. Đọc trước (kết luận trung thực)

1. [NÊU] Engine duy nhất trong bitstream là lát tự kiểm V0.9: 12 PE x SIMD16 + 12 làn RNE sau cửa sổ CSR ở `0xE800_0000`. Một job <= 8 pixel x <= 4 khối 16 phần tử x 12 kênh ra (<= 6.144 MAC). Chưa có DMA, bộ tuần tự đồ thị, LIF, đường tới DDR3 (`ENGINE_CSR_V0.md:37,40,45-47`; `STATUS_20261107.md:53-55`).
2. [NÊU] CPU nạp từng từ 32 bit qua cổng EXTS; mỗi truy cập engine có 4 wait state (`ENGINE_CSR_V0.md:20,121`). [ƯL] Mô hình CDC cho khoảng %%ahb_cycles_100%% chu kỳ AHB mỗi từ khi neural 100 MHz và %%ahb_cycles_50%% khi 50 MHz (%%ahb_mbps_100:1%% và %%ahb_mbps_50:1%% MB/s; phía lõi AE350 chưa đo).
3. [ƯL] Hệ quả: demo tối thiểu (slice + CPU) ở neural %%neural_mhz%% MHz chỉ đạt cận trên %%coarse.fps:2%% (coarse) / %%plate.fps:1%% (plate) / %%ocr.fps:1%% (OCR) / %%helmet.fps:0%% (helmet) khung hoặc ROI mỗi giây; %%bus_range%% % thời gian là bus. Slice không tăng tốc: một CPU %%cpu_mhz%% MHz tự chạy cả mạng sẽ nhanh hơn nếu cần ít hơn %%be_min:1%%-%%be_max:1%% chu kỳ mỗi MAC (phải đo bằng `mcycle`). Giá trị của slice ở giai đoạn này là kiểm bit-exact trên dữ liệu thật, không phải thông lượng.
4. [NÊU] CPU chỉ thấy DLM 64 KiB (+ ILM 64 KiB chưa dùng) và cổng DDR_H bị chặn ở mọi ảnh (ILM/DLM: `firmware/target/ae350_smoke/bsp/ae350_soc.h:29-31`; DDR_H bị chặn trong RTL: `hardware/fpga/soc/rtl/eits_soc_top.v:133-138`, `eits_soc_top_v1.v:161-166`, `eits_soc_top_v2.v:206-211`; `firmware/target/ae350_smoke/bsp/ae350_soc.h:27` và `hardware/fpga/soc/ENGINE_CSR_V0.md:14` ghi V1 là cầu DDR3, mâu thuẫn với RTL V1 và chưa được giải quyết). [ƯL từ đồ thị] Đỉnh bộ nhớ kích hoạt sống khi chạy từng node, tensor nguyên khối, không tái dùng tại chỗ, không cắt lát theo tile: coarse %%coarse.peak%% B, plate %%plate.peak%% B, OCR %%ocr.peak%% B, helmet %%helmet.peak%% B; state P4 của coarse %%coarse.state%% B. Đây là cận trên của một lịch trình, không phải cận dưới; tái dùng tại chỗ hoặc cắt lát có thể làm nhỏ hơn. Với lịch này: %%fit_sentence%%.
5. Gói có: 4 layer program, trọng số theo A6.7 (ROWS192, đồng thời là thứ tự cửa sổ WEIGHT của slice), tham số 12 làn, cấu hình LIF 2944 bit, vector vàng của mọi node (kèm accumulator), mẫu job slice lấy từ dữ liệu thật và đã đối chiếu với bộ thực thi.
6. [SUY] Nội dung hàng trọng số của DW/STEM/OCR suy từ tiêu đề formatter và mô hình Python (%%conv_layers%%/%%conv_layers%% lớp conv giải ngược khớp bit-exact với tensor hợp đồng; gói không mô phỏng formatter), chưa mô phỏng RTL. Chỉ số hàng DENSE thì được nêu rõ (`hardware/fpga/rtl/eits_weight_bank.v:19`).
7. Vector vàng từ 2 ảnh thật mỗi mô hình gần như không chạm kẹp S8 (coarse: %%coarse.conv_clamp_total%% sự kiện ở %%coarse.conv_clamp_nodes%% node conv và %%coarse.add_sat_total%% sự kiện bão hòa ở %%coarse.add_sat_nodes%% node ADD; plate/OCR/helmet: %%plate.conv_clamp_total%% / %%ocr.conv_clamp_total%% / %%helmet.conv_clamp_total%%) và không chạm bão hòa S16 của state P4 (%%coarse.state_sat%% ô): chưa phủ các nhánh kẹp (§6.5).
8. Đầu vào vector vàng là S8 sau tiền xử lý từ ảnh RGB8 (`contract/coarse/meta.json#preprocessing`). Đường camera mang đi giả định OV5640 RGB565 1280×720 (`hardware/fpga/soc/CAM_CSR_V1.md:38`; chưa chạy trên board: `hardware/fpga/soc/STATUS_20261107.md:67`; thứ tự byte chưa kiểm: `hardware/fpga/soc/DEMO_V2.md:106`). Tiền xử lý chưa nằm trong RTL (`docs/Specification.md:954`), nên đầu ra trên board sẽ không trùng từng bit với vector vàng nếu tensor đầu vào khác.
9. Ước lượng ở đây chỉ gồm tích chập và phần keo CPU; chưa gồm tiền xử lý, giải mã head, NMS, tracker, CTC, và không xét bộ nhớ có đủ hay không.

## 2. Các tệp trong gói

| Đường dẫn | Nội dung | Dùng để |
|---|---|---|
| `manifest.json` | mọi tệp: byte, SHA-256, vai trò; danh tính bundle nguồn; tùy chọn build | kiểm hash trước khi tin một tệp (`verify`) |
| `layer_program_{coarse,plate,ocr,helmet}.json` | từng node: op, hình dạng, hình học, lượng tử hóa đúng như bộ thực thi dùng, tên tensor, MAC, `executes_on` cho hai mục tiêu; tổng kết từng mô hình | bảng điều khiển cho runtime CPU và bộ tuần tự RTL |
| `contract/<model>/{graph,index,meta}.json`, `params.bin` | bản sao đúng từng byte của 4 section trong `bundle.bin` (weights i1 OIHW, bias int32 LE, M u32, shift u8, ADD/LIF) | bản gốc dạng hợp đồng; gói tự kiểm được không cần bundle |
| `weights/<model>.rows192.{bin,hex32,hex256}` | ROWS192 (§5.1) | nạp kho trọng số (hex32 = LEGACY32, hex256 = BULK256) và ghi cửa sổ WEIGHT của slice |
| `weights/<model>.params_g12.{bin,hex32}` | PARAM_G12 (§5.2) | bias/M/shift theo nhóm 12 làn |
| `weights/coarse.lif_cfg2944.{bin,hex2944}` | LIF_CFG2944 (§5.3) | cổng `cfg_values` của `eits_lif_serial_join` |
| `weights/weights_manifest.json` | chỉ mục từng lớp, ánh xạ ngược, ghim SHA-256 | testbench mở lại tensor gốc từ tệp đóng gói |
| `golden/<model>/case00,case01/` | `input.s8`, đầu ra từng node, `acc/` (S32 trước requant), `state_out.s16` | so sánh từng tầng |
| `golden/coarse/warm_chain/frame1/` | khung nóng (case01 sau case00) | LIF và state P4 |
| `slice_jobs/` | job slice thật: chuỗi ghi CSR + kỳ vọng RESULT | chạy lại bằng firmware hoặc testbench `eits_engine_top` |

## 3. Quy ước chung

- Little-endian. Activation: CHW, C-order. Trọng số: OIHW; thứ tự rút gọn là (cin trong nhóm, kh, kw), kw đổi nhanh nhất (`software/ml/integer_ops.py`, docstring `conv2d_s32`).
- dtype (numpy): `|i1` S8 (`.s8`), `|u1` (`.u8`, spike 0/1), `<i2` S16 (`.s16`), `<i4` S32 (`.s32`).
- hex ($readmemh): mỗi dòng một khối rộng W bit; byte địa chỉ thấp nhất là byte trọng số thấp nhất, tức hai chữ số hex cuối dòng. Đây đúng là quy ước của `bundle.hex`. W = 32 (từ), 256 (beat BULK256; cũng bằng một từ UI DDR3 256 bit, `V2_ARCH.md:32` [SUY]), 2944 (LIF).
- `$readmemh` nạp tuần tự từ đầu tệp. Muốn lớp ở offset X byte: nạp cả ảnh vào mảng rồi đánh chỉ số `X/4` (hex32) hoặc `X/32` (hex256); đừng dùng đối số `start` để chọn đoạn của tệp.
- JSON: khóa sắp xếp, ASCII, indent 1, xuống dòng cuối. Không có đường dẫn tuyệt đối, không có thời gian: cùng bundle cho cùng byte.

## 4. Layer program

`layer_program_<model>.json` có: `source` (SHA bundle, offset `params.bin`), `input`, `outputs`, `state` (coarse), `tensors` (hình dạng, bit, nơi sinh, lần dùng cuối), `nodes` (theo thứ tự thực thi = thứ tự `graph.layers`), `memory` (đỉnh kích hoạt, arena tĩnh ước lượng 64 B), `summary`, `evidence`, `golden`.

Mỗi node conv có `geometry` (kernel, stride, `padding_tblr` = trên, dưới, trái, phải; `padding_read_tblr` là phần đệm thực sự được đọc: stride 2 với kích thước chẵn không đọc đệm dưới/phải; `terms`, `k_blocks16`, `out_groups12`, `out_pixels`), `quant` (bias, M/shift theo kênh: tên tensor, miền giá trị; `relu`, miền kẹp, làm tròn RNE trên độ lớn), `params` (tên tensor, dtype, hình dạng, offset trong `params.bin` và `bundle.bin`, chỉ số từ trong `bundle.hex`, SHA), `cost` (MAC, phần tử requant), `packing` (chỉ số vào ROWS192 và PARAM_G12) và `executes_on`.

`executes_on.minimal_slice_demo.unit` là `slice` hoặc `cpu`; `executes_on.full_engine.status` là `native`, `native_needs_repack`, `outside_schema`, `no_rtl`, `no_frontend` hoặc `unlinked`. Mỗi mục có `reason` và `evidence` (id tra ở §12).

Quy ước `last_use` (mục `tensors`; cùng nội dung trong `notes` của mỗi layer program): tensor đầu ra của đồ thị có `last_use` = số node, tức được giữ đến hết khung, không phải đến node tiêu thụ cuối; mọi tensor khác có `last_use` = chỉ số node tiêu thụ cuối, hoặc chỉ số node sinh ra nếu không node nào dùng. Đỉnh bộ nhớ và arena ở `memory` tính theo quy ước này.

| Mô hình | node | demo tối thiểu: slice / CPU | engine đầy đủ |
|---|---:|---|---|
| coarse (`%%coarse.graph_id%%`) | %%coarse.nodes%% | %%coarse.slice_nodes%% / %%coarse.cpu_nodes%% (%%coarse.cpu_breakdown%%) | %%coarse.full_text%% |
| plate (`%%plate.graph_id%%`) | %%plate.nodes%% | %%plate.slice_nodes%% / %%plate.cpu_nodes%% (%%plate.cpu_breakdown%%) | %%plate.full_text%% |
| OCR (`%%ocr.graph_id%%`) | %%ocr.nodes%% | %%ocr.slice_nodes%% / %%ocr.cpu_nodes%% (%%ocr.cpu_breakdown%%) | %%ocr.full_text%% |
| helmet (`%%helmet.graph_id%%`) | %%helmet.nodes%% | %%helmet.slice_nodes%% / %%helmet.cpu_nodes%% (%%helmet.cpu_breakdown%%) | %%helmet.full_text%% |

## 5. Trọng số

### 5.1 ROWS192: bố cục hàng của kho trọng số A6.7 và cửa sổ WEIGHT của slice

Với mỗi lớp conv (`conv2d`, `conv2d_spike_accumulate`) theo thứ tự lớp:

```
flat[o][t]  = W_OIHW[o].reshape(-1)[t]      t = (cin trong nhóm, kh, kw); DW: cin trong nhóm = 1, t = kh*3+kw
G = ceil(Cout/12), K = ceil(terms/16)
rows[g*K + k][pe][j] = flat[12g+pe][16k+j]    (S8); bằng 0 nếu 12g+pe >= Cout hoặc 16k+j >= terms
```

Một hàng = 12 PE x 16 byte = 192 byte, byte `pe*16 + j`. Các lớp nối liền nhau (rows x 192 luôn là bội của 64 B). Một công thức duy nhất cho DENSE, STEM, DW, OCR.

- [NÊU] Hàng kho trọng số: PE0..11 -> bank0..3 -> byte0..3 (byte thấp trước); 16 trọng số S8 mỗi PE; chỉ số hàng DENSE = nhóm_kênh_ra * ceil(flat_K/16) + K_vector; phần đệm K và kênh ra phải bằng 0; rows 1..512, words đúng 48*rows (`eits_weight_bank.v:16-26`; `docs/Specification.md:819,824`).
- [NÊU] LEGACY32: từ `w` của luồng = từ `w` của tệp `.bin` = dòng `w` của `.hex32` (hàng `w/48`, đơn vị `w%48 = pe*4+bank`). BULK256: beat `b` = từ 8b..8b+7 = dòng `b` của `.hex256`, chứa PE (2c, 2c+1) của một hàng, c = 0..5 (`eits_weight_bank.v:51-55`; chỉ có ở lõi `eits_weight_bank_core_guarded`).
- [NÊU] Cửa sổ WEIGHT của slice: khối `blk`, PE `p`, từ `w` ở `0x400 + 0xC0*blk + 0x10*p + 4*w`; byte `b` = trọng số của phần tử rút gọn `16*blk + 4*w + b` của kênh ra `p` (`ENGINE_CSR_V0.md:46`; `eits_engine_top.v:128-134,282-294`). Mỗi khối chính là một hàng ROWS192. Job (g, chunk c) nạp các hàng `g*K+4c .. g*K+4c+nb-1` liên tiếp, tức từ `[48*(g*K+4c), +48*nb)` của ảnh, ghi tuần tự vào `0x400 + 4*i`.
- [SUY] Với DW/STEM/OCR công thức flat trùng với formatter: DW byte 0..8 = tap kh*3+kw, 9..15 = 0 (`eits_dw_row_formatter.v:473-474`); STEM RGB 27 tap = 16 + 11 + 5 số 0, xám 9 + 7 số 0 (`eits_stem_row_formatter.v:17-18`); OCR k = cin*5+kw, 40 khối mỗi pixel (`eits_ocr_chunk_formatter.v:16-17`). HARDWARE cần xác nhận bằng mô phỏng (§10, Q15).

Kích thước: coarse %%coarse.rows_bytes%% B (%%coarse.rows%% hàng, lớp lớn nhất %%coarse.max_rows%% hàng), plate %%plate.rows_bytes%% B (%%plate.rows%%; %%plate.max_rows%%), OCR %%ocr.rows_bytes%% B (%%ocr.rows%%; %%ocr.max_rows%% hàng = %%ocr.max_rows_bytes%% B < %%bank_bytes%% B của kho), helmet %%helmet.rows_bytes%% B (%%helmet.rows%%; %%helmet.max_rows%%). SHA-256 ghim: coarse `%%coarse.rows_sha%%`, plate `%%plate.rows_sha%%`, OCR `%%ocr.rows_sha%%`, helmet `%%helmet.rows_sha%%`.

### 5.2 PARAM_G12: bias, M, shift theo nhóm 12 làn

Với mỗi lớp conv và mỗi nhóm g (0..G-1): 36 từ u32 little-endian = `bias[12]` (bù hai), `M[12]` (U24 mở rộng 0), `SH[12]` (U6 mở rộng 0); làn không hoạt động (`12g+l >= Cout`) và head thô (`requant = false`) có M = SH = 0, làn không hoạt động có bias 0. Đây đúng thứ tự cửa sổ slice (BIAS `0x100`, RQ_M `0x140`, RQ_SH `0x180`, mỗi cửa sổ 12 từ; `ENGINE_CSR_V0.md:42-44`) và thứ tự trường lệnh conv đóng băng bias / M / shift / relu (`eits_conv_tile_controller.v:549,603-605`); luật làn không hoạt động và head thô: `eits_conv_tile_controller.v:287-294`. Mỗi nhóm 144 B, mọi ranh giới lớp đều căn 16 B. `.hex32` mỗi dòng một từ. ReLU là cờ của lớp (`activation` trong layer program): slice dùng `ST_CFG.RELU_ALL`.

### 5.3 LIF_CFG2944 (chỉ coarse)

368 B = 64 kênh x 46 bit, kênh i bắt đầu ở bit 46*i: `[23:0]` current multiplier, `[29:24]` current shift, `[45:30]` ngưỡng; bit k của vector = bit k%8 của byte k/8 (`eits_lif_serial_join.v:284-290,484-498`). Ở `%%lif_graph%%`: M = %%lif_m%%, shift = %%lif_sh%% mọi kênh%%lif_identity%%, ngưỡng %%lif_thr%%. Cách đưa 2944 bit vào chưa được nêu (Q12).

### 5.4 CONTRACT

`contract/<model>/params.bin` giữ nguyên mọi tensor ở bố cục hợp đồng (weights `|i1` OIHW; bias `<i4`; multipliers `<u4`; shifts `|u1`; ADD left/right; LIF thresholds `<i2`), mỗi tensor căn 16 B, `index.json` cho offset. ADD không có bố cục gốc vì bộ điều khiển ADD đóng băng từ chối cả %%add_total%% ADD của coarse (§8); dùng bản hợp đồng.

### 5.5 Điều HARDWARE phải xác nhận

- (a) [SUY] Nội dung hàng DW/STEM/OCR đúng như formatter đọc (chạy formatter + bộ điều khiển với ảnh ROWS192 và so với `golden`).
- (b) Hai luồng nạp khớp tệp: LEGACY32 = `.hex32`, BULK256 = `.hex256` (đọc `eits_weight_bank_core_guarded.v`, chưa đọc lại ở đợt này).
- (c) ST_CFG/cửa sổ: cửa sổ WEIGHT/SRC/BIAS/RQ giữ nội dung qua job và qua SOFT_RESET theo RTL (`eits_engine_top.v:180-194,370-394`) nhưng `ENGINE_CSR_V0.md:68` nói SOFT_RESET làm mất bias: tài liệu cũ, hay ý đồ khác?

## 6. Vector vàng

### 6.1 Tệp

`golden/<model>/case00` và `case01` là hai ca khởi động lạnh của bundle (cùng đầu vào, cùng head với `golden_index.json`). Trong mỗi ca: `input.s8`; mỗi node một tệp `<NNN>_<node>.<s8|u8|s32>` (NNN = chỉ số node, 3 chữ số; S8 trừ spike `.u8` và head `.s32`); `acc/<NNN>_<node>.s32` cho mọi node conv (S32 gồm bias, trước requant); coarse thêm `state_out.s16` (state P4 sau khung). `golden/golden_manifest.json` ghi cho từng tệp: node, chỉ số, ca, hình dạng CHW, dtype, SHA-256, loại (`input|node_output|accumulator|state_in|state_out`).

### 6.2 Chuỗi nóng (coarse)

`warm_chain/frame1`: đầu vào = `case01/input.s8`, state cũ = `state_out.s16` của case00 (cũng chép thành `state_in.s16`), `old_state` hợp lệ. Khung 0 chính là case00. Khác với case01 lạnh: %%warm_spikes%% xung (`p4_lif`) so với %%cold_spikes%%; %%warm_changed%%. Đầy đủ từng tensor, kể cả tensor không đổi: `chain.json`, khóa `differs_from_cold_case01`.

### 6.3 Dùng trong testbench

```systemverilog
reg [31:0] wimg [0:195456/4-1];                 // coarse; chỉ số lớp = offset_bytes/4 trong weights_manifest.json
initial $readmemh("weights/coarse.rows192.hex32", wimg);
reg [255:0] wbeat [0:195456/32-1];
initial $readmemh("weights/coarse.rows192.hex256", wbeat);   // beat b của lớp = wbeat[offset_bytes/32 + b]
reg [7:0] x [0:3*384*640-1]; integer fd;
initial begin fd = $fopen("golden/coarse/case00/input.s8", "rb"); void'($fread(x, fd)); $fclose(fd); end
// S32 little-endian: giá trị = {b3,b2,b1,b0}. Công cụ `hex` đổi bất kỳ tệp nhị phân sang $readmemh (§11).
```

### 6.4 Tầng RTL nào kiểm bằng tệp nào

| Tầng | Đầu vào | Kỳ vọng |
|---|---|---|
| kho trọng số LOAD/COMPUTE/READ | `weights/<m>.rows192.hex32` hoặc `.hex256` + `weights_manifest.json` | READ hàng r trả đúng 192 B của `.bin` |
| nạp nguồn DENSE/DW/STEM/OCR | tensor đầu vào của node (`input.s8` hoặc đầu ra node trước) + công thức §8 | vector 16 B của từng (pixel, khối) khớp im2col của `slice_jobs` |
| tile x OC12 (MAC + RQ) | như trên + ROWS192 + PARAM_G12 | đầu ra node `.s8`; `acc/*.s32` kiểm riêng MAC (có bias) trước requant |
| kho đầu ra typed/raw | đầu ra node theo thứ tự pixel raster của tile | head `.s32` (format 1), node S8 (format 0) |
| LIF | `p4_current` (S8) + `state_in` (khung nóng) + `lif_cfg2944` | `p4_lif` (`.u8`) và `state_out.s16` |
| toàn mạng | `input.s8` | head S32 trùng `golden_index.json` của bundle |

### 6.5 Phạm vi phủ và hạn chế

Chỉ %%coarse.conv_clamp_nodes%% node conv của coarse có kẹp S8 (%%coarse.conv_clamp_total%% sự kiện trong 2 ca) và %%coarse.add_sat_nodes%% node ADD bão hòa S8 (%%coarse.add_sat_total%% sự kiện); plate/OCR/helmet: %%plate.conv_clamp_total%% / %%ocr.conv_clamp_total%% / %%helmet.conv_clamp_total%% sự kiện kẹp. ACC quan sát tối đa %%acc_obs_range%% bit (cận L1 %%l1_range%% bit): cờ tràn S32 không bao giờ bật. State S16 không bão hòa (%%coarse.state_sat%% ô). Các biên số học (hòa tròn, tràn, SH > 55) đã được bảng 35 job firmware và testbench slice phủ, nhưng ở quy mô mạng thì chưa: cần nguồn ép biên riêng (Q18).

### 6.6 Job slice

`slice_jobs/<model>/<NNN>_<node>.<first|last>.c<chunk>.csr.txt`: mỗi node conv dày (groups = 1) có hai mẫu, `first` (nhóm pixel 0, nhóm kênh 0) và `last` (nhóm pixel cuối, nhóm kênh cuối; bỏ nếu trùng `first`), mỗi mẫu gồm mọi chunk của nó. Dòng văn bản: `W <offset 8 hex> <value 8 hex>` ghi một từ vào `0xE800_0000 + offset`; `WAIT` chờ DONE; `E <offset> <value>` kỳ vọng từ RESULT. Mỗi tệp tự đủ: bật `CTRL.ENABLE`, nạp WEIGHT, BIAS/RQ_M/RQ_SH, SRC, `ST_CFG`, `JOB_SUBMIT`, `WAIT`, %%result_words%% dòng `E` mỗi pixel (mọi từ RESULT đã được tài liệu hóa; các từ dành riêng không liệt kê), rồi xóa `IRQ_STATUS[0]`. Quy trình ghép các chunk và chỉ tiêu so sánh nằm trong `slice_jobs_manifest.json`. Bản mẫu (%%slice_nodes_total%% node dày, %%slice_samples%% mẫu, %%slice_files%% tệp) được chạy lại bằng mô hình số học Python của lát (`replay_csr_text`, `slice_job_model`) và khớp 100 % với accumulator và đầu ra của bộ thực thi Python (cả split-K). Chưa chạy trên RTL hay firmware.

## 7. Ánh xạ cho demo tối thiểu (slice V0.9, firmware AE350 chạy từng lớp)

### 7.1 CSR dùng (cơ sở `0xE800_0000`)

| Offset | Tên | Ghi chú |
|---|---|---|
| `0x004` | CTRL | bit0 ENABLE; không dùng SOFT_RESET giữa các job (§7.7) |
| `0x008` | STATUS | bit0 BUSY, bit7 DONE |
| `0x00C` | IRQ_STATUS | bit0 JOB_DONE (cùng một flop với STATUS.DONE), W1C |
| `0x014` | JOB_SUBMIT | ghi mã khác 0 |
| `0x040` | ST_CFG | `[3:0]` N_PIX-1, `[6:4]` K_BLOCKS-1, `[8]` RELU_ALL, `[9]` SKIP_RQ |
| `0x100/0x140/0x180` | BIAS / RQ_M / RQ_SH | 12 từ mỗi cửa sổ |
| `0x200..0x3FC` | SRC | 32 vector x 16 B; vector `v = pix*4 + blk`; từ `w` ở `0x200 + 16v + 4w`; byte `b` = phần tử `16*blk + 4w + b`; phát chung cho cả 12 PE |
| `0x400..0x6FC` | WEIGHT | §5.1 |
| `0x800 + 0x80p` | RESULT pixel p | từ 0..11 ACC S32; 12..14 RQ8 (làn 4j..4j+3, làn thấp ở byte thấp); 16..27 SCALED32; 28 FLAGS_A; 29 FLAGS_B |

[NÊU] `ENGINE_CSR_V0.md:25-47,49-59`; giới hạn N <= 8, K <= 4 (`:37,40`); ghi cửa sổ khi BUSY và đọc SRC/WEIGHT khi BUSY là lỗi bus (`:45-46,119`); chỉ truy cập 32 bit (`:20`). Số học: `ACC = bias + sum dot16`, `RQ8 = clamp(RNE(ACC*M/2^SH), RELU_ALL?0:-128, 127)`, SKIP_RQ làm RQ8/SCALED32/FLAGS_B bằng 0 (`:61-65`).

### 7.2 Một job

Ghi CTRL.ENABLE (0x004) trước JOB_SUBMIT đầu tiên (một lần sau reset/SOFT_RESET); ghi BIAS/RQ_M/RQ_SH (nếu đổi), SRC (`n*nb*4` từ), WEIGHT (`nb*48` từ, nếu đổi), `ST_CFG`, `JOB_SUBMIT`; chờ DONE (hoặc FAULT, xem đoạn sau §7.9); đọc RESULT; ghi 1 vào `IRQ_STATUS[0]`. Chu kỳ engine [SUY, đã khớp 548 của `ENGINE_CSR_V0.md:120`]: `4 + n*(48 + 5*nb)`, SKIP_RQ `4 + n*(40 + 5*nb)`.

### 7.3 Hợp đồng im2col (đã kiểm khớp bộ thực thi)

Pixel raster `pix = y*OW + x`; phần tử rút gọn `t = c*kh*kw + ky*kw + kx` (c trong nhóm); giá trị = `X[c][y*sh + ky - pt][x*sw + kx - pl]` nếu nằm trong ảnh, ngược lại 0; `t >= terms` thì 0. Vector (pix, khối b) = phần tử `16b..16b+15`. Nhóm 8 pixel liên tiếp theo raster; `n` = 1..8 cho nhóm cuối. Làn `l` của nhóm kênh `g` là kênh ra `12g+l`; làn thừa có bias, M, SH, trọng số bằng 0.

### 7.4 Chia job và split-K

`P = OH*OW`, `PG = ceil(P/8)`, `G = ceil(Cout/12)`, `K = ceil(terms/16)`, `chunks = ceil(K/4)`, `nb = min(4, K-4c)`; số job = `G * chunks * PG`. Chunk c dùng khối cửa sổ b = hàng `g*K + 4c + b`.

Nếu `chunks > 1` (terms > 64) hoặc lớp là head thô: mọi chunk chạy `SKIP_RQ = 1`; bias chỉ ghi ở chunk 0 (các chunk khác ghi 0); đọc ACC của các làn hoạt động + FLAGS_A (bit làn nào bật thì bỏ khung); CPU cộng S32; với lớp có requant, CPU làm RNE (§7.6) và kẹp. Không có cổng cộng-vào nên đây là cách duy nhất ở V0.9 (`eits_mac_pe.v:75`).

### 7.5 Bảng op -> đơn vị

| Node | Đơn vị | Lý do |
|---|---|---|
| conv dày (stem, 1x1, 1x5, spike_proj, head) | slice | tích vô hướng dot16 cộng bias; head thô đọc ACC |
| depthwise 3x3 | CPU | cửa sổ SRC phát chung cho cả 12 PE nên làn l không đọc được kênh của mình (`eits_engine_top.v:299-312`); mô phỏng bằng slice tốn 1 job mỗi (kênh, 8 pixel): 1/12 làn, 9/16 phần tử có ích, [ƯL] nhiều job gấp 12 lần lớp dày cùng cỡ |
| add_requant_align, recurrent_lif, nearest_upsample2x, mean 6x6, mean2 | CPU | slice không có đường tương ứng |

### 7.6 Phép tính CPU

`rne(v, sh)`: m = |v|; q = m >> sh; r = m & (2^sh - 1); nếu sh > 0 và (r > 2^(sh-1) hoặc (r == 2^(sh-1) và q lẻ)) thì q += 1; trả lại dấu (tích tối đa 55 bit: dùng 64 bit). DW: `acc = bias[c] + sum x*w` rồi `clamp(rne(acc*M[c], SH[c]), relu?0:-128, 127)`. ADD: `clamp(rne(a*Ml, Sl) + rne(b*Mr, Sr), -128, 127)`. LIF: `cur = rne(x*Mc, Sc)` (A95: đồng nhất); `v = old - (old >> 3) + cur` (dịch số học), kẹp S16; `spike = v >= thr[c]`; `mới = v - spike*thr[c]`; khởi động lạnh: old = 0, không hợp lệ. Upsample: nhân bốn mỗi mẫu. Mean 6x6: `(tổng + 18) // 36`; mean2: `(a + b + 1) // 2` (đầu vào không âm). [NÊU] `software/ml/integer_ops.py` (`_rne`, `add_aligned_s8`, `_lif`, `fixed_mean6x6`, `height_mean2`, `nearest2x_s8`); `docs/Specification.md:836-845`.

### 7.7 Vòng lặp và giả định bền cửa sổ

Weights-stationary: với mỗi (g, c): nạp WEIGHT + tham số một lần, rồi chạy mọi nhóm pixel. [NÊU theo mã] BIAS/RQ/SRC/WEIGHT/ST_CFG không có reset, nên giữ qua job và qua SOFT_RESET (`eits_engine_top.v:180-194,370-394`); chỉ khóa ghi khi BUSY. Nếu firmware gọi SOFT_RESET (ví dụ sau lỗi), phải nạp lại. Không dùng lại (nạp mọi thứ mỗi job) thì tốc độ giảm một nửa [ƯL].

### 7.8 Ví dụ: helmet `b2_pw` (1x1, %%ex_cin%% -> %%ex_cout%%, %%ex_h%%x%%ex_w%%, ReLU)

terms = %%ex_terms%%, K = %%ex_k%%, G = %%ex_g%%, P = %%ex_p%%, PG = %%ex_pg%%, số job = %%ex_jobs%%. Job (g=0, nhóm 0): N=8, nb=%%ex_k%%, `ST_CFG = %%ex_cfg%%`; SRC: pixel p, từ w ở `0x200 + 64p + 4w` (kênh 0..15 của pixel); WEIGHT: %%ex_words%% từ ở `0x400..0x4BC` = hàng 0 của lớp trong ROWS192; RQ8 của pixel p ở `0x800 + 0x80p + 0x30 + 4j`, FLAGS_A ở `+0x70`. Engine [SUY, công thức khớp một điểm 548 của `hardware/fpga/soc/ENGINE_CSR_V0.md:120`]: `4 + 8*(48+5*%%ex_k%%) = %%ex_cycles%%` chu kỳ.

### 7.9 Mã giả firmware

```c
for (g = 0; g < G; g++) for (c = 0; c < chunks; c++) {
  nb = MIN(4, K - 4*c);  skip = (chunks > 1) || raw;  relu_f = skip ? 0 : relu;
  w = img + (layer_off + 192*(g*K + 4*c)) / 4;
  for (i = 0; i < 48*nb; i++) wr(E + 0x400 + 4*i, w[i]);
  p = par + (par_off + 144*g) / 4;
  for (i = 0; i < 12; i++) wr(E + 0x100 + 4*i, c == 0 ? p[i] : 0);
  for (i = 0; i < 12; i++) { wr(E + 0x140 + 4*i, p[12+i]); wr(E + 0x180 + 4*i, p[24+i]); }
  for (pg = 0; pg < PG; pg++) {
    n = MIN(8, P - 8*pg);
    for (px = 0; px < n; px++) for (b = 0; b < nb; b++) for (k = 0; k < 4; k++)
      wr(E + 0x200 + 16*(4*px + b) + 4*k, pack4(im2col(8*pg + px, 16*(4*c + b) + 4*k)));
    wr(E + 0x040, (n-1) | ((nb-1) << 4) | (relu_f << 8) | (skip << 9));
    wr(E + 0x004, 1);   /* CTRL.ENABLE: firmware ghi một lần sau reset/SOFT_RESET (`firmware/target/ae350_smoke/src/eits_engine.c:39`); ghi lại là vô hại */
    wr(E + 0x014, 1);
    for (t = 0; ; t++) {                           /* đợi DONE */
      irq = rd(E + 0x00C);
      if (irq & 2) goto fault;                     /* IRQ_STATUS[1] FAULT: giữ đến SOFT_RESET */
      if (irq & 1) break;                          /* IRQ_STATUS[0] JOB_DONE */
      if (t >= LOOP_CAP) goto fault;               /* giới hạn vòng lặp, ví dụ theo mcycle (`EITS_TIMEOUT_JOB_CYCLES`, `firmware/target/ae350_smoke/src/eits_engine.h:31`) */
    }
    /* skip: ACC tại 0x800+0x80*px+4*lane; không: RQ8 tại +0x30+4*(lane/4), byte lane%4; FLAGS_A tại +0x70 */
    wr(E + 0x00C, 1);
  }
}
return OK;
fault:                                             /* FAULT_INFO 0x01C, SOFT_RESET, nạp lại job (Q23) */
return ERR;
```

Khi FAULT, job dừng mà không có DONE: STATUS[5] GUARD_FAILED và IRQ_STATUS[1] đặt, FAULT_INFO (0x01C) giữ nguyên nhân (`hardware/fpga/soc/ENGINE_CSR_V0.md:97-98`). Bộ đếm nhàn rỗi 4096 chu kỳ sinh F_TIMEOUT (`hardware/fpga/soc/rtl/eits_engine_top.v:634-635`); nộp job khi ENABLE = 0 sinh F_CFG (`hardware/fpga/soc/rtl/eits_engine_top.v:349-352,507-510`). Phục hồi: đọc FAULT_INFO, ghi CTRL[1] SOFT_RESET (tự xoá, xoá cả lỗi dính: `ENGINE_CSR_V0.md:28`), rồi nạp lại job (xem Q23).

## 8. Ánh xạ cho engine đầy đủ (RTL đóng băng, chưa ghép, chưa mô phỏng cả khối)

| Node | Profile | Trạng thái | Ghi chú |
|---|---|---|---|
| stem 3x3 s2 (Cin 3 hoặc 1) | STEM | native | tile đúng 8x16, vá 17x33, K = 2 (RGB) hoặc 1 (`eits_conv_tile_controller.v:328-331`); đầu ra stem của cả 4 đồ thị là bội của 8x16 (theo hình dạng đồ thị) |
| DW 3x3 (stride (2,1) ở OCR) | DW | native | K = 1, tail `0x01FF` (`:326`); tile <= 8 x 16 pixel (`:315`); kênh <= 128 và mặt phẳng <= 61440 pixel (`:310-313`), không giới hạn kích thước không gian khác (lớp lớn được chia tile) |
| 1x1 S8 | DENSE | native | Cin <= 128, K = ceil(Cin/16) (`:323-325`); T*K <= 1024 ở bộ chuyển PLAN dày (`eits_conv_parent_adapter.v:470`), <= 5120 ở bộ điều khiển (`:341`) |
| 1x1 trên S1 | DENSE_S1 | native + cần chuyển bit [SUY] | spike store và pool nguồn dùng hai bố cục |
| 1x5 Cin 128 (OCR) | OCR | native | K = %%ocr_ctx_k%%; %%ocr_ctx_g%% nhóm x %%ocr_ctx_k%% = %%ocr_ctx_rows%% hàng (`:334-337`) |
| head S32 thô | format 1 | native | coarse %%coarse.head_bytes%% B/khung vượt kho đầu ra 64 KiB: xả theo tile (`Specification.md:245`) |
| recurrent_lif 64x24x40 | `eits_lif_serial_join` | native | %%lif_vectors%% vector/khung, >= %%lif_cpv%% chu kỳ/vector (>= %%lif_cycles%%; `docs/Specification.md:310`) |
| add_requant_align | `eits_add_pair_controller` | ngoài schema | cần C == 32 và mặt phẳng 24x40, 48x80 hoặc 96x160 (`eits_add_pair_controller.v:269-283`); %%add_total%%/%%add_total%% ADD của coarse có %%add_channels%% kênh |
| nearest_upsample2x | không | không RTL | %%up_total%% lớp, %%coarse.upsample_bytes%% B đầu ra (`git grep upsample` trong `hardware/fpga/rtl` rỗng) |
| mean 6x6 (helmet) | `eits_mean96_*` | chưa nối | đề xuất DECLARED_PROPOSAL (`eits_mean96_service_frontend.v:3`) |
| height mean2 (OCR) | `mean_vector` MEAN2 | không frontend | chỉ có khối số học |

Lệnh conv một tile x OC12: bias `[2939:2556]`, M `[3227:2940]`, shift `[3299:3228]`, relu `[3311:3300]` (lane l: `32l`, `24l`, `6l`, `l`); hàng gốc `row_base = nhóm*K`; `weight_rows = G*K <= 512`; tile <= 8x16, T <= 128 (`eits_conv_tile_controller.v:263-266,310-346,549,603-605`). Chu kỳ lý tưởng một lớp = `OH*OW*K*G`; tổng: coarse %%coarse.ideal_cycles%%, plate %%plate.ideal_cycles%%, OCR %%ocr.ideal_cycles%%, helmet %%helmet.ideal_cycles%% (khớp `graph_ledger`); lệnh tile x OC12: %%coarse.commands%% / %%plate.commands%% / %%ocr.commands%% / %%helmet.commands%%. Bố cục pool nguồn và kho đầu ra không được đóng gói ở đây (gói chỉ có ROWS192, PARAM_G12 và vector vàng); xem tiêu đề của các formatter và `eits_output_store*.v`. Còn thiếu cho demo trên board: bộ tuần tự đồ thị, lớp "parent" (lệnh 3312 bit, bằng chứng và quyền đặt chỗ), DMA vá nguồn và rút đầu ra, đường CPU -> DDR3, tiền xử lý (`STATUS_20261107.md:53-55`).

## 9. Số liệu và ước lượng

| | coarse | plate | OCR | helmet |
|---|---:|---:|---:|---:|
| MAC (+ cộng S1 của spike_proj) | %%coarse.macs_text%% | %%plate.macs_text%% | %%ocr.macs_text%% | %%helmet.macs_text%% |
| trọng số + bias | %%coarse.weights%% + %%coarse.biases%% | %%plate.weights%% + %%plate.biases%% | %%ocr.weights%% + %%ocr.biases%% | %%helmet.weights%% + %%helmet.biases%% |
| đỉnh kích hoạt (node) | %%coarse.peak%% B (%%coarse.peak_node%%) | %%plate.peak%% (%%plate.peak_node%%) | %%ocr.peak%% (%%ocr.peak_node%%) | %%helmet.peak%% (%%helmet.peak_node%%) |
| đầu vào | %%coarse.input_bytes%% B | %%plate.input_bytes%% | %%ocr.input_bytes%% | %%helmet.input_bytes%% |
| số job slice | %%coarse.jobs%% | %%plate.jobs%% | %%ocr.jobs%% | %%helmet.jobs%% |
| truy cập CSR [ƯL] | %%coarse.accesses_m:2%% triệu | %%plate.accesses_m:3%% triệu | %%ocr.accesses_m:3%% triệu | %%helmet.accesses_m:3%% triệu |
| fps cận trên, slice, neural %%neural_mhz%% MHz [ƯL] | %%coarse.fps:2%% | %%plate.fps:1%% | %%ocr.fps:1%% | %%helmet.fps:0%% |
| bus / engine / CPU [ƯL] | %%coarse.share%% | %%plate.share%% | %%ocr.share%% | %%helmet.share%% |
| CPU tự chạy cả mạng, %%c_mac%% chu kỳ/MAC [ƯL] | %%coarse.cpu_fps:2%% | %%plate.cpu_fps:1%% | %%ocr.cpu_fps:1%% | %%helmet.cpu_fps:1%% |
| chu kỳ/MAC để slice hòa CPU [ƯL] | %%coarse.breakeven:1%% | %%plate.breakeven:1%% | %%ocr.breakeven:1%% | %%helmet.breakeven:1%% |
| nếu bus rảnh [ƯL] | %%coarse.bus_free:2%% | %%plate.bus_free:1%% | %%ocr.bus_free:1%% | %%helmet.bus_free:1%% |
| không dùng lại trọng số giữa job [ƯL] | %%coarse.no_reuse:2%% | %%plate.no_reuse:2%% | %%ocr.no_reuse:2%% | %%helmet.no_reuse:2%% |
| thêm 8 chu kỳ AHB phía lõi [ƯL] | %%coarse.plus8:2%% | %%plate.plus8:2%% | %%ocr.plus8:2%% | %%helmet.plus8:1%% |
| neural 25 / 100 MHz [ƯL] | %%coarse.n25:2%% / %%coarse.n100:2%% | %%plate.n25:1%% / %%plate.n100:1%% | %%ocr.n25:1%% / %%ocr.n100:1%% | %%helmet.n25:1%% / %%helmet.n100:1%% |
| engine đầy đủ, chỉ conv, lý tưởng 50 MHz (ms) [ƯL] | %%coarse.full_ms:1%% | %%plate.full_ms:2%% | %%ocr.full_ms:2%% | %%helmet.full_ms:2%% |

Phương pháp [ƯL]: `t_truy_cập = (12|13|15|17|28 chu kỳ AHB cho neural 100|80|67|50|25 MHz + chu kỳ thêm) / 50 MHz`; mỗi job `t = (từ SRC + từ kết quả + 3 ghi điều khiển + 2 đọc thăm dò) * t_truy_cập + chu kỳ_engine/f_neural + phần gom im2col của CPU vượt thời gian engine`; trọng số và tham số nạp một lần mỗi (g, c); phần CPU: DW 5 chu kỳ/MAC + 40 chu kỳ mỗi phần tử requant, ADD 90, LIF 60, upsample 2, mean 3, gom 4 chu kỳ/byte (CPU 800 MHz); head thô không tính requant trên CPU. Mọi hằng số nằm trong đầu ra của `estimate` và có thể ghi đè. Số job là số đếm chính xác của bản đồ slice (`slice_plan`): %%coarse.jobs%% / %%plate.jobs%% / %%ocr.jobs%% / %%helmet.jobs%%. Các số "lý tưởng" của engine đầy đủ là chu kỳ tối thiểu, CHƯA nhân hệ số slot 1,25–1,37 (`Specification.md:909-912`, đồ thị v1, không tính lại); chưa gồm ADD, upsample, DMA. Ở 50 MHz có 8 stage đóng băng với Fmax dưới 50 MHz (`Specification.md:981-982`; `STATUS_20261107.md:17`), nên số 50 MHz là lạc quan.

## 10. Câu hỏi mở cho HARDWARE

1. Q1 Đường cấp dữ liệu: DMA/AHB master, hub nguồn streaming, hay giữ CSR? `JOB_DESC[31:5]` mới là sơ khai, bố cục descriptor chưa có (`docs/Specification.md:1032`).
2. Q2 Trọng số (ROWS192 %%rows_total_mb:2%% MB + tham số) nằm ở đâu và đọc thế nào (flash XIP: kích thước cửa sổ, băng thông; BSP tiền nhiệm trần 2 MiB, `link.ld:4-5`)? Kích hoạt (%%ocr.peak%% B đến %%coarse.peak%% B) và state P4 (%%coarse.state%% B) nằm đâu khi DLM %%dlm_bytes%% B, ILM có ghi được như dữ liệu không, DDR_H bị chặn?
3. Q3 Chia sẻ DDR3: UI nối 1:1 với VFB, không có trọng tài (`V2_ARCH.md:51`); sẽ thêm trọng tài (VFB + engine + CPU) hay chạy mô hình từ BSRAM? Băng thông được đảm bảo chưa đo (`Specification.md:940`).
4. Q4 Hợp đồng biến thể mảng: ảnh 100/80 MHz dùng `dot16_ns`/`requant_ar4_ns` chỉ hợp lệ khi không back-pressure; engine streaming cần stall thì dùng gì?
5. Q5 Depthwise: có lộ toán hạng kích hoạt từng PE 1536 bit của mảng đóng băng không? Nếu không, %%coarse.dw%%/%%plate.dw%%/%%ocr.dw%%/%%helmet.dw%% lớp DW ở CPU.
6. Q6 Rút gọn dài hơn 64 phần tử (%%coarse.split_layers%% lớp coarse, OCR tới %%ocr.max_terms%%): mở rộng K hay thêm PSUM/cộng-vào?
7. Q7 Thông lượng bộ tuần tự: II = 1, xả kết quả chồng lấn, cửa sổ đệm đôi có nằm trong phạm vi không (hiện 3,4-12,7 MAC/chu kỳ trên 192)?
8. Q8 Độ trễ truy cập phía AE350 chưa đo (core -> EXTS, ghi posted, cache 0xE8xx); đo `mcycle` quanh N lần ghi SRC rồi báo lại để hiệu chỉnh `--extra-ahb-cycles`.
9. Q9 Tốc độ CPU: chu kỳ/MAC (vòng int8 C, dữ liệu DLM, trọng số flash), chu kỳ/phần tử requant; A25 có cache/SIMD không? So với điểm hòa vốn %%be_min:1%%-%%be_max:1%%.
10. Q10 Khối nào tạo tensor S8 CHW (letterbox, bilinear nửa điểm ảnh, làm tròn chẵn) và crop ROI từ khung 1280x720 nằm ở VFB/DDR3? Bạn có muốn vector vàng cho đường RGB565 không?
11. Q11 Vẽ hộp/chữ biển số lên HDMI: không ai ghi được DDR3 ngoài VFB; OSD ở miền video_clk hay lớp thứ hai?
12. Q12 Op ngoài conv: ADD (cần mở rộng bộ điều khiển hay CPU), upsample, mean, LIF (repack bit S1; cách đưa cấu hình 368 B).
13. Q13 Nhịp engine cho demo: PRIMARY 8/8 ở ảnh V2. Ảnh V0 100 MHz có Fmax 102,2 MHz và biên setup +0,22 ns, nhưng MPW xấu nhất −0,539 ns (xung cao của `neural_clk`) chưa được phân tích (`RESULTS_V0.md:66`; `BRINGUP.md:18`). V2B 80 MHz chỉ đóng timing với biên mỏng, và biến thể 50 MHz `place_option 4` trượt (`RESULTS_V2.md:29`). Chọn nhịp nào cho demo, và phân tích MPW −0,539 ns trước khi dùng 100 MHz?
14. Q14 Ngữ nghĩa bền cửa sổ qua SOFT_RESET (§5.5c) và sửa tài liệu.
15. Q15 Xác nhận nội dung hàng DW/STEM/OCR bằng mô phỏng formatter.
16. Q16 Xác nhận LEGACY32 = `.hex32`, BULK256 = `.hex256` trên lõi `eits_weight_bank_core_guarded`.
17. Q17 Chính sách tràn S32: RTL quấn vòng và bật cờ, bộ thực thi từ chối; firmware xử lý cờ thế nào?
18. Q18 Lấp khoảng trống phủ biên: đồng ý bổ sung bộ ép biên (ví dụ giảm shift 4 trên đầu vào vàng của từng node)?
19. Q19 Ai định nghĩa bảng chương trình nhị phân cho firmware (sinh từ layer program)?
20. Q20 Dọn dẹp: `eits_engine_top.v:11` trỏ `docs/hardware/BringUp_V0.md` không có; chốt lỗi khi nộp job lỗi che lỗi chạy; đường IRQ `EXT_INT[0]` chưa chạy; `ENGINE_CSR_V0.md:20` nói chỉ NONSEQ SINGLE nhưng RTL nhận cả SEQ/burst.
21. Q21 Khi bundle đủ chuẩn thay `bundle_b11_v2` (B09/B11), tạo lại gói bằng công cụ (xác định).
22. Q22 Giữ hay bỏ accumulator (%%acc_mb:0%% MB; `--no-acc`) và cần thêm độ rộng hex nào?
23. Q23 Giao thức lỗi: sau FAULT (IRQ_STATUS[1], STATUS[5]) job không có DONE. Firmware thoát vòng chờ thế nào (F_TIMEOUT 4096 chu kỳ hay bộ đếm riêng), đọc FAULT_INFO ra sao, và sau SOFT_RESET phải nạp lại những gì (RTL giữ BIAS/RQ/SRC/WEIGHT, xem Q14)?

## 11. Công cụ và kiểm gói

```
cd /Users/m1/Documents/EyeInTheSky_Next
PYTHONPATH=. .venv/bin/python -B -m software.public_data.hw_handoff build  --bundle <bundle_b11_v2> --out <thư mục mới>
PYTHONPATH=. .venv/bin/python -B -m software.public_data.hw_handoff verify --package <gói> [--bundle <bundle_b11_v2>]
PYTHONPATH=. .venv/bin/python -B -m software.public_data.hw_handoff hex    --in <tệp> --width-bits 256 [--offset B --nbytes B] [--out F]
PYTHONPATH=. .venv/bin/python -B -m software.public_data.hw_handoff estimate --bundle <bundle> [--neural-mhz 50] [--extra-ahb-cycles 0] [--c-mac 5]
```

`verify` đọc lại mọi hash, giải ngược ROWS192/PARAM_G12/LIF về tensor hợp đồng, chạy lại bộ thực thi từ `contract/` và so từng node, accumulator và state (cả chuỗi nóng), chạy lại mọi job slice bằng mô hình số học slice, tính lại ước lượng và kế hoạch arena. Thoát 0 khi đạt, 1 khi hỏng, 2 khi sai tham số. Gói này nặng khoảng %%package_mb:0%% MB, %%package_files%% tệp (khoảng %%noacc_mb:0%% MB nếu `--no-acc`).

## 12. Bảng nguồn

%%evidence_table%%
'''


def build_readme(context: Mapping[str, Any]) -> str:
    """README_HANDOFF_VI.md: the fixed Vietnamese template with the numbers of this build injected (no clock, no path)."""
    values = readme_values(context)
    values["evidence_table"] = evidence_table_vi()
    return render_template(README_TEMPLATE_VI, values)


# ---------------------------------------------------------------------------------------------------- package verify
def first_difference(left: Any, right: Any, path: str = "") -> str:
    """JSON path of the first difference between two parsed values ('' when equal)."""
    if type(left) is not type(right):
        return path or "<root>"
    if isinstance(left, dict):
        for key in sorted(set(left) | set(right)):
            if key not in left or key not in right:
                return f"{path}/{key}"
            found = first_difference(left[key], right[key], f"{path}/{key}")
            if found:
                return found
        return ""
    if isinstance(left, list):
        if len(left) != len(right):
            return f"{path}[len]"
        for number, (a, b) in enumerate(zip(left, right)):
            found = first_difference(a, b, f"{path}[{number}]")
            if found:
                return found
        return ""
    return "" if left == right else (path or "<root>")


def _list_files(root: Path) -> List[str]:
    found = []
    for directory, _, names in os.walk(str(root)):
        for name in names:
            found.append(str(Path(directory, name).relative_to(root)).replace("\\", "/"))
    return sorted(found)


class _Collector:
    def __init__(self) -> None:
        self.failures: List[str] = []

    def fail(self, message: str) -> None:
        self.failures.append(message)

    @contextlib.contextmanager
    def guard(self, where: str):
        """An exception inside the block becomes a failure naming ``where``; the verification goes on."""
        try:
            yield
        except Exception as error:                                  # noqa: BLE001 - reported, never swallowed silently
            self.fail(f"{where}: {type(error).__name__}: {error}")


def _check_header(doc: Mapping[str, Any], schema: str, where: str, c: _Collector) -> None:
    for key, want in (("schema", schema), ("version", VERSION), ("scope", SCOPE), ("production_export", False),
                      ("gates", GATES)):
        if doc.get(key) != want:
            c.fail(f"{where}: {key} is not {want!r}")


def _verify_manifest(package: Path, c: _Collector) -> Optional[Dict[str, Any]]:
    """manifest.json, the file list (sizes, SHA-256, roles, no unlisted file)."""
    try:
        raw = (package / MANIFEST_NAME).read_bytes()
    except OSError:
        c.fail(f"{MANIFEST_NAME}: missing or unreadable")
        return None
    try:
        manifest = load_canonical_json(raw, MANIFEST_NAME)
    except HandoffError as error:
        c.fail(str(error))
        return None
    if not isinstance(manifest, dict) or not isinstance(manifest.get("files"), list):
        c.fail(f"{MANIFEST_NAME}: malformed")
        return None
    _check_header(manifest, SCHEMA_MANIFEST, MANIFEST_NAME, c)
    if set(manifest) != MANIFEST_KEYS:
        c.fail(f"{MANIFEST_NAME}: top-level keys differ from the contract")
    if manifest.get("generator") != GENERATOR:
        c.fail(f"{MANIFEST_NAME}: generator")
    for key in ("source", "options", "conventions"):
        if not isinstance(manifest.get(key), dict):
            c.fail(f"{MANIFEST_NAME}: {key} missing")
            return None
    if manifest["source"].get("snapshot_commit") != HARDWARE_SNAPSHOT_COMMIT:
        c.fail(f"{MANIFEST_NAME}: snapshot_commit")
    entries = manifest["files"]
    paths = [entry.get("path") if isinstance(entry, dict) else None for entry in entries]
    if any(not isinstance(path, str) for path in paths):
        c.fail(f"{MANIFEST_NAME}: a files entry has no string path")
        return None
    if paths != sorted(set(paths)):
        c.fail(f"{MANIFEST_NAME}: files not unique and sorted by path")
        return None
    listed = set(paths)
    for entry in entries:
        path = entry["path"]
        if set(entry) not in ({"path", "bytes", "sha256", "role"}, {"path", "bytes", "sha256", "role", "model"}) \
                or entry["role"] not in ROLES or entry["role"] == "manifest" or path.startswith("/") \
                or ".." in path.split("/") or path == MANIFEST_NAME or not isinstance(entry["bytes"], int) \
                or not isinstance(entry["sha256"], str):
            c.fail(f"{MANIFEST_NAME}: entry {path!r} is malformed")
            continue
        if expected_role_and_model(path) != (entry["role"], entry.get("model")):
            c.fail(f"{MANIFEST_NAME}: entry {path!r} has a role or model that does not match its path")
        try:
            data = (package / path).read_bytes()
        except OSError:
            c.fail(f"{path}: listed in {MANIFEST_NAME} but missing")
            continue
        if len(data) != entry["bytes"]:
            c.fail(f"{path}: size differs from {MANIFEST_NAME}")
        elif sha256_hex(data) != entry["sha256"]:
            c.fail(f"{path}: SHA-256 differs from {MANIFEST_NAME}")
    for path in _list_files(package):
        if path != MANIFEST_NAME and path not in listed:
            c.fail(f"{path}: not listed in {MANIFEST_NAME}")
    return manifest


def _verify_manifest_semantics(package: Path, manifest: Mapping[str, Any], c: _Collector) -> None:
    """Every descriptive field of manifest.json that the rest of the package can confirm (so that a flipped byte anywhere in
    manifest.json fails): key sets, conventions, options against the files present, the graph digests against
    contract/ and the layer programs, and the bundle identity against the copies in the two data manifests and the README."""
    source, options, files = manifest["source"], manifest["options"], manifest["files"]
    with c.guard(MANIFEST_NAME):
        if set(source) != SOURCE_KEYS or set(options) != OPTION_KEYS:
            c.fail(f"{MANIFEST_NAME}: source / options keys differ from the contract")
            return
        if manifest["conventions"] != conventions_block():
            c.fail(f"{MANIFEST_NAME}: conventions differ from the contract")
        roles = [entry["role"] for entry in files]
        by_path = {entry["path"]: entry for entry in files}
        for key, present in (("accumulators", "golden_acc" in roles), ("hex", any(r.startswith("weights_hex") for r in roles)),
                             ("slice_jobs", "slice_job" in roles)):
            if options[key] is not present:
                c.fail(f"{MANIFEST_NAME}: options.{key} does not match the files present")
        if options["neural_mhz"] not in (25, 50, 67, 80, 100) or type(options["neural_mhz"]) is not int:
            c.fail(f"{MANIFEST_NAME}: options.neural_mhz")
        models = sorted(entry["model"] for entry in files if entry["role"] == "layer_program")
        if sorted(source["graphs"]) != models:
            c.fail(f"{MANIFEST_NAME}: source.graphs models differ from the layer programs present")
        for model in models:
            graph_file = by_path.get(f"contract/{model}/graph.json")
            if graph_file is None or graph_file["sha256"] != source["graphs"].get(model):
                c.fail(f"{MANIFEST_NAME}: source.graphs[{model}] differs from the SHA-256 of contract/{model}/graph.json")
            program = _json_file(package, f"layer_program_{model}.json")
            if program["graph_sha256"] != source["graphs"].get(model) or \
                    program["source"]["bundle_bin_sha256"] != source["bundle_bin_sha256"]:
                c.fail(f"layer_program_{model}.json: identity differs from {MANIFEST_NAME} source")
            if program["summary"]["minimal_slice_demo"]["estimate"]["neural_mhz"] != options["neural_mhz"]:
                c.fail(f"layer_program_{model}.json: estimate neural_mhz differs from {MANIFEST_NAME} options")
        for path in ("weights/weights_manifest.json", "golden/golden_manifest.json"):
            if _json_file(package, path).get("source") != source_copy(source):
                c.fail(f"{path}: source differs from {MANIFEST_NAME} source")
        readme = _read(package, README_NAME).decode("utf-8")
        if vi_int(source["bundle_bin_bytes"]) not in readme:
            c.fail(f"{README_NAME}: does not name the bundle size of {MANIFEST_NAME}")


def _read(package: Path, path: str) -> bytes:
    return (package / path).read_bytes()


def _json_file(package: Path, path: str) -> Any:
    return load_canonical_json(_read(package, path), path)


def _verify_contract(package: Path, manifest: Mapping[str, Any], c: _Collector
                     ) -> Dict[str, Dict[str, Any]]:
    """Contract copies: canonical, registered graph, strict tensor unpack. Returns {model: graph, layers, index}."""
    result: Dict[str, Dict[str, Any]] = {}
    for model, digest in sorted(manifest["source"].get("graphs", {}).items()):
        with c.guard(f"contract/{model}"):
            graph_raw = _read(package, f"contract/{model}/graph.json")
            graph = json.loads(graph_raw)
            if ib.json_bytes(graph) != graph_raw:
                raise HandoffError("graph.json is not canonical")
            if graph_sha256(graph) != digest:
                raise HandoffError("graph digest differs from manifest.json source.graphs")
            graph = ib.dev_graph_snapshot(graph)
            index_raw = _read(package, f"contract/{model}/index.json")
            index = json.loads(index_raw)
            if ib.json_bytes(index) != index_raw:
                raise HandoffError("index.json is not canonical")
            meta_raw = _read(package, f"contract/{model}/meta.json")
            if ib.json_bytes(json.loads(meta_raw)) != meta_raw:
                raise HandoffError("meta.json is not canonical")
            if index.get("graph_sha256") != digest or index.get("blob_sha256") != sha256_hex(
                    _read(package, f"contract/{model}/params.bin")):
                raise HandoffError("index.json does not describe graph / params.bin")
            layers = ib.unpack_parameters(graph, _read(package, f"contract/{model}/params.bin"), index["entries"])
            result[model] = {"graph": graph, "layers": layers, "index": index}
    return result


def _verify_against_bundle(package: Path, manifest: Mapping[str, Any], bundle: Path, contract: Mapping[str, Any],
                           c: _Collector) -> None:
    """Contract copies equal the bundle sections; the golden heads / state / inputs equal the bundle's golden files."""
    with c.guard("bundle"):
        data = (bundle / ib.BUNDLE_FILE).read_bytes()
        if sha256_hex(data) != manifest["source"]["bundle_bin_sha256"]:
            c.fail("bundle.bin: SHA-256 differs from manifest.json source.bundle_bin_sha256")
        raw_manifest = (bundle / ib.MANIFEST_FILE).read_bytes()
        if sha256_hex(raw_manifest) != manifest["source"]["bundle_manifest_sha256"]:
            c.fail("bundle manifest.json: SHA-256 differs from manifest.json source.bundle_manifest_sha256")
        sections = {entry["name"]: entry for entry in json.loads(raw_manifest)["sections"]}
        for model in contract:
            for part in ib.SECTION_PARTS:
                section = sections[f"{model}/{part}"]
                if data[section["offset"]:section["offset"] + section["nbytes"]] != _read(package, f"contract/{model}/{part}"):
                    c.fail(f"contract/{model}/{part}: differs from the bundle section")
        golden = read_golden_index(bundle)
        if golden["sha256"] != manifest["source"]["golden_index_sha256"]:
            c.fail("golden_index.json: SHA-256 differs from manifest.json source.golden_index_sha256")
        gm = _json_file(package, "golden/golden_manifest.json")
        by_path = {entry["path"]: entry for entry in gm["files"]}
        for model, content in contract.items():
            for number, case in enumerate(CASES):
                entry = golden["models"][model]["cases"][number]
                inp = by_path.get(f"golden/{model}/{case}/input.s8")
                if inp is None or inp["sha256"] != entry["input"]["sha256"]:
                    c.fail(f"golden/{model}/{case}/input.s8: differs from golden_index.json")
                for head in content["graph"]["outputs"]:
                    node = next(n for n in content["graph"]["layers"] if n["output"] == head["id"])
                    idx = content["graph"]["layers"].index(node)
                    got = by_path.get(f"golden/{model}/{case}/{idx:03d}_{node['name']}.s32")
                    if got is None or got["sha256"] != entry[head["id"]]["sha256"]:
                        c.fail(f"golden/{model}/{case}/{idx:03d}_{node['name']}.s32: differs from golden_index.json")
                if "p4_state" in entry:
                    got = by_path.get(f"golden/{model}/{case}/state_out.s16")
                    if got is None or got["sha256"] != entry["p4_state"]["sha256"]:
                        c.fail(f"golden/{model}/{case}/state_out.s16: differs from golden_index.json")


def _verify_weights(package: Path, contract: Mapping[str, Any], c: _Collector) -> Dict[str, Any]:
    """Inverse packings, hex files and the weights manifest. Returns {model: images}."""
    images_by_model: Dict[str, Any] = {}
    try:
        wm = _json_file(package, "weights/weights_manifest.json")
    except (HandoffError, OSError) as error:
        c.fail(f"weights/weights_manifest.json: {error}")
        return images_by_model
    _check_header(wm, SCHEMA_WEIGHTS, "weights/weights_manifest.json", c)
    for model, content in contract.items():
        with c.guard(f"weights/{model}"):
            graph, layers = content["graph"], content["layers"]
            block = wm["models"][model]
            images = build_weight_images(graph, layers)
            images_by_model[model] = images
            rows_blob = _read(package, block["rows192"]["file"])
            params_blob = _read(package, block["params_g12"]["file"])
            if block["graph_sha256"] != graph_sha256(graph):
                c.fail(f"weights/weights_manifest.json: graph_sha256 of {model}")
            for stem, blob in (("rows192", rows_blob), ("params_g12", params_blob)):
                if block[stem]["bytes"] != len(blob) or block[stem]["sha256"] != sha256_hex(blob):
                    c.fail(f"weights/weights_manifest.json: {model} {stem} bytes / sha256 differ from the file")
            if first_difference(weights_layer_rows(graph, layers, images, content["index"]), block["layers"]):
                c.fail(f"weights/weights_manifest.json: layers of {model} differ when recomputed")
            if block["rows192"]["rows"] != sum(r["rows"] for r in images["rows192_layers"]):
                c.fail(f"weights/weights_manifest.json: rows of {model}")
            for info in images["rows192_layers"]:
                chunk = rows_blob[info["offset_bytes"]:info["offset_bytes"] + info["nbytes"]]
                weights = layers[info["layer"]]["weights"]
                back = unpack_rows192(chunk, info["cout"], info["terms"])
                if not np.array_equal(back, weights.reshape(weights.shape[0], -1)):
                    c.fail(f"weights/{model}.rows192.bin: layer {info['layer']} does not unpack to the contract tensor")
                if sha256_hex(chunk) != info["sha256"]:
                    c.fail(f"weights/{model}.rows192.bin: layer {info['layer']} sha256")
            if rows_blob != images["rows192"]:
                c.fail(f"weights/{model}.rows192.bin: differs from the image packed from contract/")
            for info in images["params_g12_layers"]:
                node = next(n for n in graph["layers"] if n["name"] == info["layer"])
                fields = layers[info["layer"]]
                bias, mult, shift = unpack_params_g12(params_blob[info["offset_bytes"]:info["offset_bytes"] + info["nbytes"]],
                                                      fields["weights"].shape[0], bool(node["requant"]))
                good = np.array_equal(bias, fields["bias"] if "bias" in fields else np.zeros_like(bias))
                if node["requant"]:
                    good = good and np.array_equal(mult, fields["multipliers"]) and np.array_equal(shift, fields["shifts"])
                if not good:
                    c.fail(f"weights/{model}.params_g12.bin: layer {info['layer']} does not unpack to the contract tensors")
            if params_blob != images["params_g12"]:
                c.fail(f"weights/{model}.params_g12.bin: differs from the image packed from contract/")
            lif = block.get("lif_cfg2944")
            if (images["lif_cfg"] is None) != (lif is None):
                c.fail(f"weights/{model}.lif_cfg2944: presence differs from the graph")
            elif lif is not None:
                raw = _read(package, lif["file"])
                thr, mult, shift = unpack_lif_cfg2944(raw)
                fields = layers[images["lif_node"]]
                if not (np.array_equal(thr, fields["thresholds"]) and np.array_equal(mult, fields["current_multipliers"])
                        and np.array_equal(shift, fields["current_shifts"])):
                    c.fail(f"{lif['file']}: does not unpack to the contract tensors")
            if wm.get("hex"):
                for stem, data, widths in (("rows192", rows_blob, (32, 256)), ("params_g12", params_blob, (32,))):
                    for width in widths:
                        path = block[stem].get(f"hex{width}", {}).get("file")
                        if path is None:
                            c.fail(f"weights/{model}.{stem}: hex{width} missing")
                        elif _read(package, path) != hex_text(data, width).encode("ascii"):
                            c.fail(f"{path}: differs from the .bin image")
                if lif is not None and _read(package, lif["hex2944"]["file"]) != hex_text(
                        _read(package, lif["file"]), 2944).encode("ascii"):
                    c.fail(f"{lif['hex2944']['file']}: differs from the .bin image")
    return images_by_model


def _verify_layer_programs(package: Path, manifest: Mapping[str, Any], contract: Mapping[str, Any],
                           images_by_model: Mapping[str, Any], c: _Collector) -> None:
    """Consumer checks of every layer program, then the full rebuild from contract/ must equal the stored bytes."""
    for model, content in contract.items():
        path = f"layer_program_{model}.json"
        with c.guard(path):
            raw = _read(package, path)
            program = load_canonical_json(raw, path)
            _check_header(program, SCHEMA_LAYER_PROGRAM, path, c)
            graph, layers = content["graph"], content["layers"]
            if program["graph_sha256"] != graph_sha256(graph) or program["source"]["bundle_bin_sha256"] != \
                    manifest["source"]["bundle_bin_sha256"] or program["source"]["snapshot_commit"] != HARDWARE_SNAPSHOT_COMMIT:
                c.fail(f"{path}: identity (graph / bundle / snapshot)")
            nodes = program["nodes"]
            if len(nodes) != len(graph["layers"]):
                c.fail(f"{path}: node count differs from the graph")
            produced = {program["input"]["id"]}
            entries = {entry["name"]: entry for entry in content["index"]["entries"]}
            mac_total = 0
            for node in nodes:
                where = f"{path}: node {node['index']} {node['name']}"
                if node["op"] not in NODE_OPS or node["class"] not in NODE_CLASSES:
                    c.fail(f"{where}: op / class enumeration")
                if any(name not in produced for name in node["inputs"]):
                    c.fail(f"{where}: input not produced earlier")
                produced.add(node["output"])
                if node["op"] in CONV_OPS:
                    geom = node["geometry"]
                    kh, kw = geom["kernel_hw"]
                    sh, sw = geom["stride_hw"]
                    pt, pb, pl, pr = geom["padding_tblr"]
                    _, h, w = node["in_shape_chw"]
                    if node["out_shape_chw"][1:] != [(h + pt + pb - kh) // sh + 1, (w + pl + pr - kw) // sw + 1]:
                        c.fail(f"{where}: out_shape differs from the geometry formula")
                    if "macs" in node["cost"]:
                        mac_total += node["cost"]["macs"]
                    if geom["padding_read_tblr"][1] > pb or geom["padding_read_tblr"][3] > pr:
                        c.fail(f"{where}: padding_read exceeds the padding")
                    for field, info in node["params"].items():
                        entry = entries.get(info["tensor"])
                        if entry is None or entry["sha256"] != info["sha256"] or entry["offset"] != info["params_bin_offset"]:
                            c.fail(f"{where}: params {field} not in contract/index.json with that sha256")
                    rows = node["packing"]["rows192"]
                    if rows["offset_bytes"] + rows["nbytes"] > len(images_by_model[model]["rows192"]):
                        c.fail(f"{where}: rows192 offset outside the image")
                for target in (node["executes_on"]["minimal_slice_demo"], node["executes_on"]["full_engine"]):
                    for ident in target["evidence"]:
                        if ident not in program["evidence"]:
                            c.fail(f"{where}: evidence {ident} not defined")
                if node["executes_on"]["minimal_slice_demo"]["unit"] not in ("slice", "cpu") or \
                        node["executes_on"]["minimal_slice_demo"]["mode"] not in MODES or \
                        node["executes_on"]["full_engine"]["status"] not in STATUSES or \
                        node["executes_on"]["full_engine"]["unit"] not in FULL_UNITS or \
                        node["executes_on"]["full_engine"]["kind"] not in FULL_KINDS:
                    c.fail(f"{where}: executes_on enumeration")
            if mac_total != program["summary"]["macs"]:
                c.fail(f"{path}: sum(cost.macs) differs from summary.macs")
            for ident, info in program["evidence"].items():
                if ident not in EVIDENCE or info["source"] != EVIDENCE[ident][0] or info["certainty"] != EVIDENCE[ident][1] \
                        or any(part not in CERTAINTY for part in info["certainty"].split("+")):
                    c.fail(f"{path}: evidence {ident} differs from the module table")
            # the estimate and the arena plan recomputed from the stored constants
            stored = program["summary"]["minimal_slice_demo"]["estimate"]
            if first_difference(estimate_from_assumptions(graph, stored["assumptions"]), stored):
                c.fail(f"{path}: estimate differs when recomputed from its stored assumptions")
            table = tensor_table(graph)
            placements, arena = plan_arena(table)
            if placements != program["memory"]["arena_plan_estimate"]["placements"] or \
                    arena != program["memory"]["arena_plan_estimate"]["arena_bytes"]:
                c.fail(f"{path}: arena plan differs when recomputed")
            lifetime = {row["name"]: row for row in table}
            placed = program["memory"]["arena_plan_estimate"]["placements"]
            for i, a in enumerate(placed):
                for b in placed[i + 1:]:
                    la, lb = lifetime[a["tensor"]], lifetime[b["tensor"]]
                    live_together = not (la["last_use"] < lb["produced"] or lb["last_use"] < la["produced"])
                    if live_together and a["offset"] < b["offset"] + b["size"] and b["offset"] < a["offset"] + a["size"]:
                        c.fail(f"{path}: arena overlap of live tensors {a['tensor']} / {b['tensor']}")
                        break
            if program["memory"]["peak_live"]["bytes"] != peak_live(table, len(graph["layers"]))[0]:
                c.fail(f"{path}: peak_live differs when recomputed")
            rebuilt = build_layer_program(model, graph, layers, content["index"], images_by_model[model],
                                          {"bundle_bin_sha256": program["source"]["bundle_bin_sha256"],
                                           "params_bin": program["source"]["params_bin"]}, stored["assumptions"])
            difference = first_difference(rebuilt, program)
            if difference:
                c.fail(f"{path}: differs from the program rebuilt from contract/ at {difference}")


def _read_array(package: Path, path: str, dtype: str, shape: Sequence[int]) -> np.ndarray:
    return np.frombuffer(_read(package, path), dtype=np.dtype(dtype)).reshape(tuple(shape))


def _verify_golden_and_slices(package: Path, manifest: Mapping[str, Any], contract: Mapping[str, Any],
                              images_by_model: Mapping[str, Any], c: _Collector) -> None:
    """Re-run the executor from contract/ on the golden inputs and compare every golden file; regenerate and replay the
    slice-job traces and combine them against the golden accumulators / outputs."""
    options = manifest["options"]
    accumulators = bool(options.get("accumulators"))
    try:
        gm = _json_file(package, "golden/golden_manifest.json")
    except (HandoffError, OSError) as error:
        c.fail(f"golden/golden_manifest.json: {error}")
        return
    _check_header(gm, SCHEMA_GOLDEN, "golden/golden_manifest.json", c)
    listed = {entry["path"]: entry for entry in manifest["files"]}
    declared = {entry["path"]: entry for entry in gm["files"]}
    for path, entry in declared.items():
        if path not in listed or listed[path]["sha256"] != entry["sha256"] or listed[path]["bytes"] != entry["bytes"]:
            c.fail(f"{path}: golden_manifest entry differs from manifest.json")
    for path, entry in listed.items():
        if entry["role"] in ("golden_input", "golden_node", "golden_acc", "golden_state") and path not in declared:
            c.fail(f"{path}: not described by golden_manifest.json")
    slice_manifest = None
    if options.get("slice_jobs"):
        try:
            slice_manifest = _json_file(package, "slice_jobs/slice_jobs_manifest.json")
            _check_header(slice_manifest, SCHEMA_SLICEJOBS, "slice_jobs/slice_jobs_manifest.json", c)
            listed_jobs = sum(1 for entry in manifest["files"] if entry["role"] == "slice_job")
            if slice_manifest["files"] != listed_jobs or slice_manifest["recipe"] != SLICE_RECIPE:
                c.fail("slice_jobs/slice_jobs_manifest.json: file count or recipe differs")
        except (HandoffError, OSError) as error:
            c.fail(f"slice_jobs/slice_jobs_manifest.json: {error}")
    for model, content in contract.items():
        with c.guard(f"golden/{model}"):
            graph, layers = content["graph"], content["layers"]
            executor = ib.IntegerExecutor(graph, layers)
            shape = tuple(graph["input"]["shape_chw"])
            per_case, results, inputs = [], {}, {}
            for case in CASES:
                codes = _read_array(package, f"golden/{model}/{case}/input.s8", "|i1", shape)
                result = executor.forward(codes, trace=True)
                inputs[case], results[case] = codes, result
                for path, data, _ in frame_files(model, graph, case, case, codes, result, accumulators):
                    if path not in listed:
                        c.fail(f"{path}: expected golden file is missing from the package")
                    elif _read(package, path) != data:
                        c.fail(f"{path}: differs from the executor run on the golden input")
                per_case.append(case_stats(graph, layers, codes, result))
            coverage = merge_case_stats(per_case, graph, layers)
            block = gm["models"][model]
            if first_difference(coverage, block["coverage"]):
                c.fail(f"golden/golden_manifest.json: coverage of {model} differs when recomputed")
            if block["graph_sha256"] != graph_sha256(graph) or block["input"] != {"shape_chw": list(shape), "dtype": "|i1"}:
                c.fail(f"golden/golden_manifest.json: identity of {model}")
            for head in graph["outputs"]:
                node_index = next(i for i, n in enumerate(graph["layers"]) if n["output"] == head["id"])
                info = block["heads"].get(head["id"], {})
                want = {"node": graph["layers"][node_index]["name"], "shape_chw": list(head["shape_chw"]),
                        "dtype": tensor_dtype(head["bits"])}
                if {k: info.get(k) for k in want} != want:
                    c.fail(f"golden/golden_manifest.json: head {head['id']} of {model} differs when recomputed")
                for case in CASES:
                    path = f"golden/{model}/{case}/{node_index:03d}_{graph['layers'][node_index]['name']}.s32"
                    if info.get("bundle_golden_sha256", {}).get(case) != sha256_hex(_read(package, path)):
                        c.fail(f"{path}: differs from the bundle golden sha256 recorded in golden_manifest.json")
            if executor.has_state:
                warm = executor.forward(inputs[CASES[1]], old_state=results[CASES[0]]["state"], trace=True)
                for path, data, _ in frame_files(model, graph, "warm_chain/frame1", "warm_frame1", None, warm,
                                                 accumulators, state_in=results[CASES[0]]["state"]):
                    if path not in listed:
                        c.fail(f"{path}: expected golden file is missing from the package")
                    elif _read(package, path) != data:
                        c.fail(f"{path}: differs from the executor warm run")
                chain = _json_file(package, f"golden/{model}/warm_chain/chain.json")
                differs = warm_differs(graph, warm, results[CASES[1]])
                if chain.get("differs_from_cold_case01") != differs or chain["spike_count"]["warm_frame1"] != int(
                        warm["stats"]["spike_count"]) or chain["spike_count"]["cold_case01"] != per_case[1]["spike_count"]:
                    c.fail(f"golden/{model}/warm_chain/chain.json: differs when recomputed")
            if slice_manifest is not None:
                _verify_slices(package, model, graph, layers, images_by_model[model], results[CASES[0]], inputs[CASES[0]],
                               slice_manifest, listed, accumulators, c)


def _verify_slices(package: Path, model: str, graph: Mapping[str, Any], layers: Mapping[str, Any], images: Mapping[str, Any],
                   trace: Mapping[str, Any], codes: np.ndarray, slice_manifest: Mapping[str, Any],
                   listed: Mapping[str, Any], accumulators: bool, c: _Collector) -> None:
    samples = slice_manifest["models"].get(model, {}).get("samples", [])
    paths = {graph["input"]["id"]: f"golden/{model}/case00/input.s8"}
    acc_paths: Dict[str, str] = {}
    for index, node in enumerate(graph["layers"]):
        ext = ext_for_dtype(np.dtype(trace["nodes"][node["output"]].dtype).str)
        paths[node["output"]] = f"golden/{model}/case00/{index:03d}_{node['name']}{ext}"
        if accumulators and node["op"] in CONV_OPS:
            acc_paths[node["output"]] = f"golden/{model}/case00/acc/{index:03d}_{node['name']}.s32"
    files, entries = build_slice_samples(model, graph, layers, images, trace, codes, paths, acc_paths)
    if first_difference(entries, samples):
        c.fail(f"slice_jobs/slice_jobs_manifest.json: samples of {model} differ when regenerated")
    expected_files = {path: data for path, data in files}
    for path in sorted(expected_files):
        if path not in listed:
            c.fail(f"{path}: expected slice job is missing from the package")
        elif _read(package, path) != expected_files[path]:
            c.fail(f"{path}: differs from the job regenerated from the golden data")
    for path, entry in listed.items():
        if entry["role"] == "slice_job" and entry.get("model") == model and path not in expected_files:
            c.fail(f"{path}: slice job that the manifest recipe does not produce")
    for sample in samples:
        with c.guard(f"slice job {model} {sample['node']} {sample['which']}"):
            node = graph["layers"][sample["node_index"]]
            geom = conv_geometry(node)
            flags = slice_node_flags(node, geom)
            chunk_words = []
            for path in sample["files"]:
                replayed, checked = replay_csr_text(_read(package, path).decode("ascii"))
                if checked == 0:
                    c.fail(f"{path}: no expected RESULT word")
                chunk_words.append([replayed.result[p] for p in range(sample["n_pix"])])
            out_golden = _read_array(package, sample["output_file"], np.dtype(trace["nodes"][node["output"]].dtype).str,
                                     node["output_shape_chw"])
            acc_golden = (_read_array(package, sample["acc_file"], "<i4", node["output_shape_chw"])
                          if sample.get("acc_file") else None)
            for problem in combine_sample(node, geom, flags, chunk_words, sample["group"], sample["pixel_first"],
                                          sample["n_pix"], layers[node["name"]], acc_golden, out_golden):
                c.fail(f"slice job {model} {sample['node']} {sample['which']}: {problem}")


def _verify_readme(package: Path, manifest: Mapping[str, Any], c: _Collector) -> None:
    """The README must equal the template rendered from the package's own layer programs, manifests and file list."""
    with c.guard(README_NAME):
        models = sorted(manifest["source"]["graphs"])
        slice_models: Dict[str, Any] = {}
        if manifest["options"]["slice_jobs"]:
            slice_models = _json_file(package, "slice_jobs/slice_jobs_manifest.json")["models"]
        records = [entry for entry in manifest["files"] if entry["role"] != "readme"]
        context = {"programs": {m: _json_file(package, f"layer_program_{m}.json") for m in models},
                   "golden": _json_file(package, "golden/golden_manifest.json")["models"],
                   "weights": _json_file(package, "weights/weights_manifest.json")["models"],
                   "slice_models": slice_models, "bundle_bin_bytes": manifest["source"]["bundle_bin_bytes"],
                   "bundle_bin_sha256": manifest["source"]["bundle_bin_sha256"],
                   "accumulators": manifest["options"]["accumulators"], "hex": manifest["options"]["hex"],
                   "slice_jobs": manifest["options"]["slice_jobs"], "neural_mhz": manifest["options"]["neural_mhz"],
                   "records": records, "acc_bytes": sum(r["bytes"] for r in records if r["role"] == "golden_acc")}
        want = build_readme(context).split("\n")
        have = _read(package, README_NAME).decode("utf-8").split("\n")
        for number, (a, b) in enumerate(zip(want, have), 1):
            if a != b:
                c.fail(f"{README_NAME}: line {number} differs from the README rendered from the package data")
                return
        if len(want) != len(have):
            c.fail(f"{README_NAME}: length differs from the README rendered from the package data")


def verify_package(package_dir: Any, bundle_dir: Any = None, shallow: bool = False) -> List[str]:
    """Check a package. Returns the list of failures (empty = pass). Shallow: file list, sizes, SHA-256, canonical JSON
    and headers. Deep (default): also the contract tensors, inverse ROWS192 / PARAM_G12 / LIF packings, hex files, the
    layer programs (consumer checks and a rebuild from contract/), an executor re-run of every golden file, the warm chain,
    the estimate and arena recompute and a replay of every slice job; with ``bundle_dir`` the contract copies and the golden
    heads / state / inputs are also compared with the bundle itself."""
    package = Path(package_dir)
    c = _Collector()
    if not package.is_dir():
        raise UsageError("PACKAGE_DIR not found")
    try:
        _verify(package, bundle_dir, shallow, c)
    except Exception as error:                                   # noqa: BLE001 - a corrupt package must fail, not crash
        c.fail(f"verify aborted ({MANIFEST_NAME} or a listed file is malformed): {type(error).__name__}: {error}")
    return c.failures


def _verify(package: Path, bundle_dir: Any, shallow: bool, c: _Collector) -> None:
    manifest = _verify_manifest(package, c)
    if manifest is None:
        return
    for entry in manifest["files"]:
        if entry["path"].endswith((".json",)) and entry["role"] not in ("contract",):
            with c.guard(entry["path"]):
                load_canonical_json(_read(package, entry["path"]), entry["path"])
    with c.guard(README_NAME):
        if manifest["source"]["bundle_bin_sha256"] not in _read(package, README_NAME).decode("utf-8"):
            c.fail(f"{README_NAME}: does not name the bundle SHA-256 of {MANIFEST_NAME}")
    _verify_manifest_semantics(package, manifest, c)
    if shallow:
        return
    contract = _verify_contract(package, manifest, c)
    _verify_readme(package, manifest, c)
    if bundle_dir is not None:
        _verify_against_bundle(package, manifest, Path(bundle_dir), contract, c)
    images = _verify_weights(package, contract, c)
    _verify_layer_programs(package, manifest, contract, images, c)
    _verify_golden_and_slices(package, manifest, contract, images, c)


# ---------------------------------------------------------------------------------------------------------- CLI
_ESTIMATE_OPTIONS = (("--extra-ahb-cycles", "extra_ahb_cycles", float), ("--c-mac", "c_mac", float),
                     ("--c-rq", "c_rq", float), ("--c-gather", "c_gather_per_byte", float), ("--c-add", "c_add", float),
                     ("--c-lif", "c_lif", float), ("--c-up", "c_up", float), ("--c-mean", "c_mean", float),
                     ("--c-partial-add", "c_partial_add", float), ("--cpu-mhz", "cpu_mhz", float),
                     ("--ahb-mhz", "ahb_mhz", float), ("--polls-per-job", "polls_per_job", int),
                     ("--ctrl-writes-per-job", "ctrl_writes_per_job", int))


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="python -B -m software.public_data.hw_handoff",
        description="Software handoff package for the HARDWARE session (08/11/2026); CANDIDATE_UNQUALIFIED development "
                    "evidence, not a production export. Exit 0 ok, 1 failed check, 2 usage / I/O error.")
    sub = parser.add_subparsers(dest="command", required=True)
    build = sub.add_parser("build", help="write the package into a NEW directory (never overwrites, never writes into "
                                         "the bundle)")
    build.add_argument("--bundle", required=True, help="bundle directory (read only)")
    build.add_argument("--out", required=True, help="new or empty output directory")
    build.add_argument("--neural-mhz", type=int, default=50, choices=(25, 50, 67, 80, 100),
                       help="engine clock of the stored performance estimate")
    build.add_argument("--no-acc", action="store_true", help="omit the accumulator files (54 MB for the real bundle)")
    build.add_argument("--no-hex", action="store_true", help="omit the .hex32 / .hex256 / .hex2944 dumps")
    build.add_argument("--no-slice-jobs", action="store_true", help="omit slice_jobs/")
    verify = sub.add_parser("verify", help="check a package (deep by default)")
    verify.add_argument("--package", required=True)
    verify.add_argument("--bundle", help="also compare the contract copies and golden heads with this bundle")
    verify.add_argument("--shallow", action="store_true", help="hashes, file list, canonical JSON and headers only")
    hexp = sub.add_parser("hex", help="binary file -> $readmemh text, one line per W-bit chunk (lowest byte last)")
    hexp.add_argument("--in", dest="source", required=True)
    hexp.add_argument("--width-bits", type=int, required=True, help="positive multiple of 8, e.g. 32, 256, 2944")
    hexp.add_argument("--offset", type=int, default=0, help="first byte")
    hexp.add_argument("--nbytes", type=int, default=None, help="bytes to convert (default: to the end)")
    hexp.add_argument("--out", help="output file (refuses to overwrite); default stdout")
    est = sub.add_parser("estimate", help="print the performance estimate [estimate] of the minimal demo; writes nothing")
    est.add_argument("--bundle", required=True)
    est.add_argument("--neural-mhz", type=int, default=50, choices=(25, 50, 67, 80, 100))
    for flag, _, kind in _ESTIMATE_OPTIONS:
        est.add_argument(flag, type=kind, default=None)
    est.add_argument("--json", action="store_true", help="print the full result as JSON")
    return parser


def _cmd_build(args: argparse.Namespace) -> int:
    summary = build_package(args.bundle, args.out, neural_mhz=args.neural_mhz, accumulators=not args.no_acc,
                            with_hex=not args.no_hex, slice_jobs=not args.no_slice_jobs)
    print(f"built {summary['files']} files, {summary['bytes'] / 1e6:.1f} MB; manifest.json sha256 {summary['manifest_sha256']}")
    return 0


def _cmd_verify(args: argparse.Namespace) -> int:
    failures = verify_package(args.package, args.bundle, args.shallow)
    mode = "shallow" if args.shallow else "deep"
    if not failures:
        print(f"verify OK ({mode}{', with bundle' if args.bundle else ''})")
        return 0
    print(f"verify FAILED ({mode}): {len(failures)} failure(s)")
    for failure in failures[:10]:
        print("  - " + failure)
    if len(failures) > 10:
        print(f"  ... and {len(failures) - 10} more")
    return 1


def _cmd_hex(args: argparse.Namespace) -> int:
    if args.width_bits <= 0 or args.width_bits % 8 or args.offset < 0 or (args.nbytes is not None and args.nbytes < 0):
        raise UsageError("hex: --width-bits must be a positive multiple of 8, --offset / --nbytes non-negative")
    data = Path(args.source).read_bytes()
    if args.offset > len(data):
        raise UsageError("hex: --offset beyond the end of the file")
    end = len(data) if args.nbytes is None else min(len(data), args.offset + args.nbytes)
    text = hex_text(data[args.offset:end], args.width_bits)
    if args.out:
        with open(args.out, "xb") as handle:
            handle.write(text.encode("ascii"))
        print(f"wrote {text.count(chr(10))} line(s) of {args.width_bits} bit to the output file")
    else:
        sys.stdout.write(text)
    return 0


def _cmd_estimate(args: argparse.Namespace) -> int:
    parsed = ib.read_bundle(Path(args.bundle))
    overrides: Dict[str, Any] = {"neural_mhz": args.neural_mhz}
    for flag, key, _ in _ESTIMATE_OPTIONS:
        value = getattr(args, flag[2:].replace("-", "_"))
        if value is not None:
            overrides[key] = value
    results = {model: estimate_model(content["graph"], overrides) for model, content in parsed.items()}
    if args.json:
        sys.stdout.write(pretty_json_bytes(results).decode("ascii"))
        return 0
    first = next(iter(results.values()))
    print(f"performance estimate {ESTIMATE_TAG} of the minimal demo (V0.9 slice fed by CSR + AE350 CPU), neural "
          f"{first['neural_mhz']} MHz; excluded: {ESTIMATE_EXCLUDED}")
    print("%-8s %9s %7s %6s %6s %6s %9s %11s %9s %9s %9s %9s %9s %9s %9s" % (
        "model", "unit", "fps", "bus%", "eng%", "cpu%", "jobs", "accesses", "cpu-only", "breakeven", "bus-free", "no-reuse",
        "+8ahb", "n25", "n100"))
    for model, est in results.items():
        bd, total, wi = est["breakdown_seconds"], est["seconds_per_unit"], est["what_if"]
        cpu = bd["cpu_nodes"] + bd["cpu_post"] + bd["gather_excess"]
        breakeven = est["breakeven_cpu_cycles_per_mac"]
        print("%-8s %9s %7.3f %6.1f %6.1f %6.1f %9d %11d %9.3f %9s %9.3f %9.3f %9.3f %9.3f %9.3f" % (
            model, est["unit"], est["fps_upper_bound"], 100 * bd["bus"] / total, 100 * bd["engine"] / total,
            100 * cpu / total, est["jobs"], est["bus_accesses"], est["cpu_only_baseline"]["fps"],
            "-" if breakeven is None else "%.2f" % breakeven, wi["bus_free_fps"], wi["no_weight_reuse_fps"],
            wi["extra_ahb_cycles_8_fps"], wi["neural_25_fps"], wi["neural_100_fps"]))
    print("assumptions: " + json.dumps(first["assumptions"], sort_keys=True))
    print("fps / unit columns are upper bounds per second of the unit shown; breakeven = CPU cycles per MAC at which a CPU "
          "that runs the whole network alone matches the slice-fed demo")
    return 0


BUILD_OPTIONS = ("--bundle", "--out", "--neural-mhz", "--no-acc", "--no-hex", "--no-slice-jobs")


def main(argv: Optional[Sequence[str]] = None) -> int:
    """CLI entry point; returns the exit code (0 ok, 1 failed check, 2 usage / I/O error). A bare option list that starts
    with a ``build`` option (``--bundle DIR --out DIR``) is read as the ``build`` command."""
    parser = build_parser()
    arguments = list(sys.argv[1:] if argv is None else argv)
    if arguments and arguments[0] in BUILD_OPTIONS:
        arguments.insert(0, "build")
    try:
        args = parser.parse_args(arguments)
    except SystemExit as stop:
        return 0 if stop.code in (None, 0) else 2
    handlers = {"build": _cmd_build, "verify": _cmd_verify, "hex": _cmd_hex, "estimate": _cmd_estimate}
    try:
        return handlers[args.command](args)
    except (UsageError, OSError, ib.BundleError) as error:
        print(f"error: {type(error).__name__}: {error}", file=sys.stderr)
        return 2
    except HandoffError as error:
        print(f"error: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
