"""Compile frozen R6P2 geometry into development-only finite schedule metadata.

This module never loads weights, evaluates tensors, quantizes, trains or drives
hardware. The direct-script CLI needs only Python's standard library. Importing
through software.ml also invokes that package's existing initializer.

Dense K follows OIHW: k=((ic*kh)+ky)*kw+kx. Depthwise K is ky*kw+kx;
its PEs consume different channel windows. One weight set is resident at a time.
The IR field widths below describe this metadata format, not a physical MMIO ABI.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from typing import Any

if __package__:
    from .graphs import DEFAULT_GRAPH_PATH, FROZEN_GRAPH_SHA256, GRAPH_IDS, load_graph_tables
else:
    from graphs import DEFAULT_GRAPH_PATH, FROZEN_GRAPH_SHA256, GRAPH_IDS, load_graph_tables

SCHEMA = "EITS_NEXT_FINITE_SCHEDULE_METADATA_1"
PE = 12
SIMD = 16
BANKS_PER_PE = 4
BANK_ROWS = 512
WORD_BYTES = 4
ROW_BYTES = PE * SIMD
MAX_K_BLOCKS = 64
SOURCE_BANK_BYTES = 65536
SCRATCH_BYTES = 65536
METADATA_BYTES = 16384
P4_STATE_BYTES = 122880
CONV_OPS = {"conv2d", "conv2d_spike_accumulate"}
OPCODES = {"dense": 1, "depthwise": 2, "spike_projection": 3,
           "add_requant_align": 4, "nearest_upsample2x": 5,
           "recurrent_lif": 6, "mean_fixed_6x6": 7, "height_mean_fixed2": 8}
IR_WIDTHS = {"graph_index": 8, "layer_id": 16, "tensor_index": 16,
             "shape_dimension": 16, "tile_ordinal": 32, "tile_origin_signed": 16,
             "bank_row_address": 9, "bank_row_count": 10, "pe_index": 4,
             "bank_index": 2, "lane_index": 4, "k_block_index": 6,
             "k_block_count": 7, "byte_count": 32, "arithmetic_count": 64}


class ScheduleError(ValueError):
    """A graph cannot be represented in this finite development metadata IR."""


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise ScheduleError(message)


def _uint(value: Any, bits: int, name: str, minimum: int = 0) -> int:
    _require(type(value) is int and minimum <= value < (1 << bits),
             f"{name}: unsigned{bits} bound/type")
    return value


def _signed(value: int, bits: int, name: str) -> int:
    _require(-(1 << (bits - 1)) <= value < (1 << (bits - 1)), f"{name}: signed{bits} bound")
    return value


def _shape(value: Any) -> list[int]:
    _require(type(value) is list and len(value) == 3, "CHW shape required")
    return [_uint(x, 16, "shape dimension", 1) for x in value]


def _elements(shape: list[int]) -> int:
    return _uint(shape[0] * shape[1] * shape[2], 32, "tensor elements", 1)


def _bytes(elements: int, bits: int) -> int:
    _require(type(bits) is int and bits in (1, 8, 32), "Only packed binary, S8 and S32 tensor storage supported")
    return _uint((elements * bits + 7) // 8, 32, "tensor/patch bytes", 1)


def _ceil(n: int, d: int) -> int:
    return (n + d - 1) // d


def _tensor(tensor_id: str, index: int, shape: list[int], bits: int, producer: int,
            nonnegative: bool = False) -> dict[str, Any]:
    _require(type(tensor_id) is str and tensor_id and tensor_id.isascii(), "Invalid tensor ID")
    _uint(index, 16, "tensor index")
    count = _elements(shape)
    return {"id": tensor_id, "index": index, "shape_chw": shape, "semantic_bits": bits,
            "storage_bytes": _bytes(count, bits), "storage": "CHW_PACKED_LSB_BITS" if bits == 1 else "CHW",
            "element_bit_index": "(c*H+y)*W+x" if bits == 1 else "((c*H+y)*W+x)*semantic_bits",
            "packed_binary_bit_order": "byte=floor(bit_index/8), bit=bit_index%8, least significant first" if bits == 1 else None,
            "producer": producer, "consumers": [], "nonnegative_relu_0_127": nonnegative,
            "binding": "DDR_LEASE_REQUIRED; no physical address or DMA alignment bound here"}


def _spatial_tiles(shape: list[int], patch_kind: str, input_shape: list[int],
                   kernel: list[int] | None = None, stride: list[int] | None = None,
                   padding: list[int] | None = None) -> list[dict[str, Any]]:
    _, ho, wo = shape
    _, hi, wi = input_shape
    th, tw = min(8, ho), min(16, wo)
    tiles = []
    for oy in range(0, ho, th):
        for ox in range(0, wo, tw):
            oh, ow = min(th, ho - oy), min(tw, wo - ox)
            if patch_kind == "conv":
                assert kernel is not None and stride is not None and padding is not None
                sy, sx = oy * stride[0] - padding[0], ox * stride[1] - padding[2]
                ph, pw = (oh - 1) * stride[0] + kernel[0], (ow - 1) * stride[1] + kernel[1]
            elif patch_kind == "nearest":
                sy, sx = oy // 2, ox // 2
                ph, pw = (oy + oh - 1) // 2 - sy + 1, (ox + ow - 1) // 2 - sx + 1
            elif patch_kind == "mean36":
                sy, sx, ph, pw = 0, 0, 6, 6
            elif patch_kind == "mean2":
                sy, sx, ph, pw = 0, ox, 2, ow
            else:
                sy, sx, ph, pw = oy, ox, oh, ow
            valid = [max(0, sy), min(hi, sy + ph), max(0, sx), min(wi, sx + pw)]
            _require(valid[0] < valid[1] and valid[2] < valid[3], "Empty source patch")
            tiles.append({"ordinal": _uint(len(tiles), 32, "tile ordinal"),
                          "output_yx": [oy, ox], "output_hw": [oh, ow],
                          "source_origin_yx_signed": [_signed(sy, 16, "source y"), _signed(sx, 16, "source x")],
                          "source_patch_hw_including_zero_halo": [ph, pw],
                          "valid_source_rectangle_y0_y1_x0_x1": valid,
                          "zero_halo_tblr": [max(0, -sy), max(0, sy + ph - hi),
                                             max(0, -sx), max(0, sx + pw - wi)]})
    return tiles


def _buffers(tiles: list[dict[str, Any]], source_channels: int, input_bits: int,
             output_bits: int, input_count: int = 1, accumulator: bool = True,
             state: bool = False) -> dict[str, Any]:
    source = max(_bytes(source_channels * t["source_patch_hw_including_zero_halo"][0] *
                        t["source_patch_hw_including_zero_halo"][1], input_bits) for t in tiles)
    points = max(t["output_hw"][0] * t["output_hw"][1] for t in tiles)
    psum = PE * points * 4 if accumulator else 0
    output = _bytes(PE * points, output_bits)
    source_total = _uint(source * input_count, 32, "combined source patch bytes")
    _require(source_total <= SOURCE_BANK_BYTES, "Source patch exceeds one64KiB bank")
    _require(psum + output <= SCRATCH_BYTES, "Disjoint psum/output slices exceed64KiB scratch")
    return {"source_patch_channels_per_input": source_channels,
            "source_patch_max_bytes_per_input": source, "source_total_max_bytes": source_total,
            "source_input_offsets_bytes": [source * i for i in range(input_count)],
            "source_banks": 2, "source_bank_capacity_bytes": SOURCE_BANK_BYTES,
            "source_ownership": "One complete source tile per leased bank; DMA next bank and COMPUTE current bank. ADD keeps both inputs in disjoint slices of current bank.",
            "psum_bytes": psum, "psum_scratch_offset_bytes": 0,
            "output_bytes": output, "output_scratch_offset_bytes": psum,
            "scratch_capacity_bytes": SCRATCH_BYTES,
            "state_tile_read_bytes_max": PE * points * 2 if state else 0,
            "port_mapping": "UNPROVED; logical capacities do not establish native ports, banking or physical fit"}


def _conv(node: dict[str, Any], tensors: dict[str, dict[str, Any]]) -> dict[str, Any]:
    ci, hi, wi = node["input_shape_chw"]
    co, ho, wo = node["output_shape_chw"]
    kh, kw = node["kernel_hw"]
    sh, sw = node["stride_hw"]
    pt, pb, pl, pr = node["padding_tblr"]
    _require([kh, kw] in ([1, 1], [3, 3], [1, 5]) and sh in (1, 2) and sw in (1, 2),
             "Unsupported native convolution geometry")
    _require(all(type(p) is int and 0 <= p <= 2 for p in (pt, pb, pl, pr)), "Unsupported conv padding")
    groups = node["groups"]
    depthwise = groups == ci and ci == co and groups != 1
    _require(groups == 1 or (depthwise and [kh, kw] == [3, 3]), "Unsupported grouped convolution")
    _require((hi + pt + pb - kh) // sh + 1 == ho and (wi + pl + pr - kw) // sw + 1 == wo,
             "Convolution output geometry mismatch")
    spike = node["op"] == "conv2d_spike_accumulate"
    kind = "spike_projection" if spike else "depthwise" if depthwise else "dense"
    _require(not spike or (groups == 1 and [kh, kw] == [1, 1]), "Unsupported spike projection")
    input_bits = 1 if spike else 8
    _require(node["activation_bits"] == input_bits and tensors[node["inputs"][0]]["semantic_bits"] == input_bits,
             "Convolution input storage width mismatch")
    _require(node["weight_bits"] == 8 and node["accumulator_bits"] == 32 and node["weight_layout"] == "OIHW",
             "Unsupported conv numeric/layout envelope")
    _require(node["bias"] is True and type(node["requant"]) is bool, "Bias/requant descriptor mismatch")
    output_bits = node["output_bits"]
    _require(output_bits in (8, 32) and node["requant"] == (output_bits == 8), "Raw-head/requant width mismatch")
    _require(node["activation"] in ("relu", "none") and (output_bits != 32 or node["activation"] == "none"),
             "Unsupported convolution activation")
    k = (ci // groups) * kh * kw
    blocks, oc_groups = _ceil(k, SIMD), _ceil(co, PE)
    _require(blocks <= MAX_K_BLOCKS, "Reduction exceeds native candidate64blocks")
    rows = blocks * oc_groups
    _require(1 <= rows <= BANK_ROWS, "Full resident layer exceeds512weight rows")
    _uint(rows, 10, "weight row count", 1)
    useful = _uint(co * ho * wo * k, 64, "useful arithmetic")
    issued = _uint(rows * ROW_BYTES * ho * wo, 64, "issued arithmetic")
    _require(node["terms_per_output"] == k and node["weights_count"] == co * k and
             node["bias_count"] == co and node["useful_ops"] == useful, "Frozen conv counts disagree")
    _require(node["issued_ops_by_layout"]["PE12_SIMD16"]["flat_K"] == issued, "Frozen issued count disagrees")
    tiles = _spatial_tiles(node["output_shape_chw"], "conv", node["input_shape_chw"],
                           [kh, kw], [sh, sw], [pt, pb, pl, pr])
    buffers = _buffers(tiles, PE if depthwise else ci, input_bits, output_bits)
    proposal = node["PE12_reference_tile_proposal"]
    # The frozen table names the maximum real channels in a block, while its
    # psum/output byte counts reserve all12 physical PE slots, including tails.
    checks = {"output_spatial_hw": [min(8, ho), min(16, wo)], "output_channels_per_block": min(PE, co),
              "worst_unclipped_source_patch_hw": [max(t["source_patch_hw_including_zero_halo"][0] for t in tiles),
                                                   max(t["source_patch_hw_including_zero_halo"][1] for t in tiles)],
              "source_patch_channels": PE if depthwise else ci,
              "logical_source_patch_bytes": buffers["source_patch_max_bytes_per_input"],
              "INT32_partial_sum_tile_bytes": buffers["psum_bytes"],
              "logical_output_tile_bytes_padded12channels": buffers["output_bytes"]}
    mismatches = {key: {"pinned": proposal[key], "derived": value}
                  for key, value in checks.items() if proposal[key] != value}
    _require(not mismatches, f"{node['name']}: Frozen tile proposal mismatch: {mismatches}")
    padded_channels = oc_groups * PE
    metadata = padded_channels * (4 + (5 if node["requant"] else 0))
    _require(metadata <= METADATA_BYTES, "Layer bias/M/shift descriptor exceeds16KiB metadata envelope")
    row_table = [{"row": group * blocks + block, "output_channel_group": group,
                  "k_block": block, "k_start": block * SIMD, "valid_k_terms": min(SIMD, k - block * SIMD),
                  "output_channels_by_pe": [group * PE + pe if group * PE + pe < co else None for pe in range(PE)]}
                 for group in range(oc_groups) for block in range(blocks)]
    return {"mode": kind, "opcode": OPCODES[kind], "kernel_hw": [kh, kw], "stride_hw": [sh, sw],
            "padding_tblr": [pt, pb, pl, pr], "groups": groups,
            "counts": {"useful_MAC": 0 if spike else useful, "issued_MAC": 0 if spike else issued,
                       "useful_AC_opportunities": useful if spike else 0, "issued_AC_opportunities": issued if spike else 0,
                       "ideal_arithmetic_cycles": issued // (PE * SIMD), "useful_weight_bytes": co * k,
                       "padded_weight_reload_bytes": rows * ROW_BYTES, "bias_channels": co,
                       "requant_output_elements": co * ho * wo if node["requant"] else 0,
                       "total_RNE_elements": co * ho * wo if node["requant"] else 0},
            "weight_bank": {"rows": rows, "last_row_address": rows - 1, "k_terms": k, "k_blocks": blocks,
                            "output_channel_groups": oc_groups, "bytes_per_pe": rows * SIMD,
                            "load_word_count": rows * PE * BANKS_PER_PE,
                            "padding_zero_bytes": rows * ROW_BYTES - co * k,
                            "row_formula": "floor(oc/12)*ceil(K/16)+floor(k/16)",
                            "pe_formula": "oc%12", "bank_formula": "(k%16)//4", "word_byte_formula": "k%4",
                            "K_formula": "ky*kw+kx" if depthwise else "((ic*kh)+ky)*kw+kx",
                            "load_word_ordinal": "row*48+pe*4+bank",
                            "word_encoding": "four raw signed-INT8 bit patterns; lane bank*4+byte at bits8*byte+7:8*byte",
                            "zero_requirement": "All k>=K and missing output-channel PEs contain zero bytes; LOAD supplies every word, including tails",
                            "rows_metadata": row_table},
            "channel_metadata": {"storage_status": "VALUES_ABSENT_UNCALIBRATED", "bias_S32_bytes": padded_channels * 4,
                                 "requant_U24_in_U32_bytes": padded_channels * 4 if node["requant"] else 0,
                                 "requant_U6_shift_bytes": padded_channels if node["requant"] else 0,
                                 "bytes_total": metadata, "padding": "Unused channel entries require deterministic zero; unused PEs must not publish outputs"},
            "activation_delivery": {"mode": "INDEPENDENT_CHANNEL_WINDOWS" if depthwise else "SHARED_FLAT_K_BROADCAST",
                                    "logical_vector_bytes_per_issue": PE * SIMD if depthwise else SIMD,
                                    "live_kernel_lanes_per_pe": k if depthwise else None,
                                    "input_channel": "output_channel_group*12+pe; missing channelPE fills zero" if depthwise else "floor(k/(kh*kw))",
                                    "kernel_yx": "ky=floor(k/kw)%kh, kx=k%kw",
                                    "source_yx": "output_y*sh+ky-pt, output_x*sw+kx-pl",
                                    "source_patch_layout": "CHW with separate channel for eachPE" if depthwise else "CHW across allCin; packedLSBbits for binary",
                                    "tail_lanes": "Zero-fill k>=K; tensor border padding is numeric zero",
                                    "binary_unpack": "Packed CHW bits must be gathered into16 separate0/1 operands; native unpack/AC mode unproved" if spike else None},
            "loop_order": ["spatial_tile_raster", "output_channel_group", "valid_output_pixel_raster", "k_block"],
            "tile_count_with_channel_groups": _uint(len(tiles) * oc_groups, 32, "tile-group count"),
            "maximum_valid_channels_per_block": min(PE, co), "physical_channels_per_block": PE,
            "edge_policy": "Only actual edge-tile pixels issue arithmetic; padded channel/K lanes remain issued",
            "tiles": tiles, "buffers": buffers,
            "numeric_requirements": {"activation": node["activation"], "bias_once": "first Kblock of each output",
                                     "accumulator": "S32; learned-weight/bias overflow bound not proven",
                                     "output": "per-channel C3 RNE/clamp" if node["requant"] else "rawS32 with absent calibrated scale metadata"}}


def _other(node: dict[str, Any], tensors: dict[str, dict[str, Any]]) -> dict[str, Any]:
    op = node["op"]
    _require(op in OPCODES, "Unsupported non-convolution operator")
    ci, hi, wi = node["input_shape_chw"]
    co, ho, wo = node["output_shape_chw"]
    bits = tensors[node["inputs"][0]]["semantic_bits"]
    _require(bits == 8, "Non-convolution operator requires signed8 input")
    _require(co == ci, "Non-convolution channel mismatch")
    state = op == "recurrent_lif"
    numeric: dict[str, Any]
    patch = "pointwise"
    if op == "add_requant_align":
        _require(len(node["inputs"]) == 2 and node["input_shape_chw"] == node["output_shape_chw"] and node["output_bits"] == 8,
                 "ADD shape/width mismatch")
        _require(all(tensors[s]["semantic_bits"] == 8 for s in node["inputs"]), "ADD input width mismatch")
        numeric = {"input_rescales_per_output": 2, "sum": "S32 in common output units then clampS8; no third rescale", "scale_values": "ABSENT"}
    elif op == "nearest_upsample2x":
        _require([co, ho, wo] == [ci, 2 * hi, 2 * wi] and node["output_bits"] == 8, "Nearest2 shape/width mismatch")
        patch = "nearest"
        numeric = {"operation": "copy source(y//2,x//2); no interpolation or quantization"}
    elif state:
        _require(node["input_shape_chw"] == node["output_shape_chw"] == [64, 24, 40] and node["output_bits"] == 1,
                 "Only frozen P4 LIF shape supported")
        _require(node["state"]["bits"] == 16 and node["state"]["bytes"] == P4_STATE_BYTES and
                 node["state"]["shape_chw"] == [64, 24, 40] and node["state"]["leak_shift_proposal"] == 3,
                 "Persistent state envelope mismatch")
        numeric = {"revision": "C3 widened33 preclamp; S16 state, channel positiveS16 threshold, RNE S32 current scale",
                   "threshold_values_and_current_scales": "ABSENT_UNCALIBRATED", "threshold_count": 64,
                   "state_commit": "Entire map only after successful frame commit; abort/gap invalidates map, cold reads zero",
                   "state_ownership": "Exclusive every-frame coarse invocation; ROI never updates state; one timestep"}
    elif op in {"mean_fixed_6x6", "height_mean_fixed2"}:
        mean36 = op == "mean_fixed_6x6"
        _require([hi, wi, ho, wo] == [6, 6, 1, 1] if mean36 else hi == 2 and ho == 1 and wi == wo,
                 "Fixed mean geometry mismatch")
        _require(tensors[node["inputs"][0]]["nonnegative_relu_0_127"] and node["output_bits"] == 8 and
                 node["terms_per_output"] == (36 if mean36 else 2), "Fixed mean range/terms mismatch")
        patch = "mean36" if mean36 else "mean2"
        numeric = {"precondition": "ENFORCED producerReLU0..127", "rounding": "C3 positive half-up fixed divisor; native/QAT proof absent"}
    else:
        raise ScheduleError("Unsupported operator")
    _require(len(node["inputs"]) == (2 if op == "add_requant_align" else 1), "Operator input count mismatch")
    tiles = _spatial_tiles(node["output_shape_chw"], patch, node["input_shape_chw"])
    count = _elements(node["output_shape_chw"])
    if "non_MAC_output_elements" in node:
        _require(node["non_MAC_output_elements"] == count, "Frozen non-MAC count mismatch")
    return {"mode": op, "opcode": OPCODES[op], "numeric_requirements": numeric,
            # input_scale_align_elements is deliberately ADD-only. LIF current
            # S8->S32 RNE is a different stage and has its own explicit counter.
            "counts": {"non_MAC_output_elements": count, "input_scale_align_elements": 2 * count if op == "add_requant_align" else 0,
                       "lif_current_scale_elements": count if state else 0,
                       "total_RNE_elements": 2 * count if op == "add_requant_align" else count if state else 0,
                       "reduction_input_elements": count * node.get("terms_per_output", 1) if "mean" in op else 0},
            "channel_groups": _ceil(co, PE), "tiles": tiles,
            "buffers": _buffers(tiles, PE, bits, node["output_bits"], len(node["inputs"]),
                                accumulator=op != "nearest_upsample2x", state=state),
            "tile_count_with_channel_groups": _uint(len(tiles) * _ceil(co, PE), 32, "non-MAC tile count"),
            "edge_policy": "Only real channels/cells are written; padded12channel slots never create semantic state",
            "service_cycles": "UNKNOWN; element counts are not folded into192MAC throughput"}


def _compile_graph(graph: dict[str, Any], graph_index: int) -> dict[str, Any]:
    _uint(graph_index, 8, "graph index")
    source = graph["input"]
    _require(source["bits"] == 8 and source["layout"] == "CHW" and source["signed"] is True, "Input envelope mismatch")
    tensors = {source["id"]: _tensor(source["id"], 0, _shape(source["shape_chw"]), 8, -1)}
    layers = []
    totals = {key: 0 for key in ("useful_MAC", "issued_MAC", "useful_AC_opportunities", "issued_AC_opportunities",
                               "ideal_arithmetic_cycles", "useful_weight_bytes", "padded_weight_reload_bytes", "bias_channels",
                               "requant_output_elements", "input_scale_align_elements", "lif_current_scale_elements",
                               "total_RNE_elements")}
    non_mac: dict[str, int] = {}
    state_count = 0
    for ordinal, node in enumerate(graph["layers"]):
        _require(_uint(node["id"], 16, "layer id") == ordinal, "Layer IDs must be ordered zero-based")
        input_shape, output_shape = _shape(node["input_shape_chw"]), _shape(node["output_shape_chw"])
        _require(node["output"] not in tensors and all(s in tensors for s in node["inputs"]), "Invalid tensor producer/consumer")
        _require(all(tensors[s]["shape_chw"] == input_shape for s in node["inputs"]), "Input shape mismatch")
        for s in node["inputs"]:
            tensors[s]["consumers"].append(ordinal)
        compiled = _conv(node, tensors) if node["op"] in CONV_OPS else _other(node, tensors)
        tensors[node["output"]] = _tensor(node["output"], ordinal + 1, output_shape, node["output_bits"], ordinal,
                                         node.get("activation") == "relu" or node["op"] in {"mean_fixed_6x6", "height_mean_fixed2"})
        if node["op"] == "recurrent_lif":
            state_count += 1
        if node["op"] not in CONV_OPS:
            non_mac[node["op"]] = non_mac.get(node["op"], 0) + _elements(output_shape)
        for key in totals:
            totals[key] = _uint(totals[key] + compiled["counts"].get(key, 0), 64, key)
        layers.append({"id": ordinal, "name": node["name"], "op": node["op"],
                       "inputs": node["inputs"], "input_tensor_indices": [tensors[s]["index"] for s in node["inputs"]],
                       "output": node["output"], "output_tensor_index": ordinal + 1,
                       "input_shape_chw": input_shape, "output_shape_chw": output_shape, **compiled})
    outputs = graph["outputs"]
    for output in outputs:
        _require(output["id"] in tensors and tensors[output["id"]]["shape_chw"] == output["shape_chw"] and
                 tensors[output["id"]]["semantic_bits"] == output["bits"], "Graph output mismatch")
        tensors[output["id"]]["consumers"].append(len(layers))
    _require(state_count == (1 if graph["id"].startswith("perception_") else 0), "Persistent state count mismatch")
    writes, reads, peak = 0, 0, 0
    for tensor in tensors.values():
        _require(tensor["consumers"], "Unconsumed tensor")
        tensor["last_consumer"] = max(tensor["consumers"])
        pinned = graph["analytics"]["tensor_lifetimes"].get(tensor["id"])
        _require(pinned is not None and pinned["shape_chw"] == tensor["shape_chw"] and
                 pinned["bits"] == tensor["semantic_bits"] and pinned["producer"] == tensor["producer"] and
                 pinned["last_consumer"] == tensor["last_consumer"], "Frozen tensor lifetime mismatch")
        tensor["release"] = "After last consumer/graph-output completion ACK; never alias a live input"
        if tensor["producer"] >= 0:
            writes += tensor["storage_bytes"]
        reads += tensor["storage_bytes"] * sum(c < len(layers) for c in tensor["consumers"])
    for ordinal in range(len(layers)):
        peak = max(peak, sum(t["storage_bytes"] for t in tensors.values()
                             if 0 <= t["producer"] <= ordinal <= t["last_consumer"]))
    analytics = graph["analytics"]
    checks = {"useful_dense_MAC": totals["useful_MAC"], "dense_AC_opportunities_before_spike_sparsity": totals["useful_AC_opportunities"],
              "conv_weight_coefficients": totals["useful_weight_bytes"], "conv_bias_channels": totals["bias_channels"],
              "requant_conv_output_elements": totals["requant_output_elements"], "non_MAC_elements_by_op": non_mac,
              "full_tensor_no_inplace_peak_live_bytes_excluding_input_weights_persistent_state": peak}
    _require(all(analytics[key] == value for key, value in checks.items()), "Frozen aggregate counts/lifetimes disagree")
    issued_reference = analytics["issued_dense_MAC_by_layout"]["PE12_SIMD16"]
    _require(issued_reference["flat_K"] == totals["issued_MAC"] and
             issued_reference["AC_flat_K_opportunities"] == totals["issued_AC_opportunities"],
             "Frozen aggregate issued arithmetic disagrees")
    conv_layers = [layer for layer in layers if layer["op"] in CONV_OPS]
    _require(max(layer["weight_bank"]["bytes_per_pe"] for layer in conv_layers) ==
             analytics["weight_bank_payload_max_per_PE_bytes"]["PE12_SIMD16"]["max_bytes_per_PE"],
             "Frozen maximum perPE payload disagrees")
    reference = analytics["materialized_activation_reference_schedule"]
    _require(reference["layer_outputs_written_bytes"] == writes and reference["consumer_input_reads_bytes"] == reads,
             "Frozen packed-tensor materialized traffic disagrees")
    _uint(writes + reads, 32, "materialized read/write bytes")
    _uint(peak, 32, "peak live bytes")
    _require(totals["total_RNE_elements"] == totals["requant_output_elements"] +
             totals["input_scale_align_elements"] + totals["lif_current_scale_elements"],
             "RNE stage accounting mismatch")
    totals["non_MAC_elements_by_op"] = non_mac
    return {"id": graph["id"], "graph_index": graph_index, "source_status": graph["status"],
            "layers": layers, "tensors": list(tensors.values()), "outputs": outputs, "counts": totals,
            "materialized_reference": {"tensor_write_bytes": writes, "consumer_read_bytes": reads,
                                       "read_write_bytes": writes + reads, "peak_live_bytes_excluding_input_state_weights": peak,
                                       "boundary": "Each output materialized once, each input read once per consumer; not measured/minimum DDR traffic"},
            "persistent_state": {"maps": state_count, "bytes": P4_STATE_BYTES if state_count else 0,
                                 "threshold_S16_bytes": 128 if state_count else 0,
                                 "current_scale_U24_in_U32_plus_shift_bytes": 320 if state_count else 0,
                                 "read_write_bytes_per_frame": 2 * P4_STATE_BYTES if state_count else 0},
            "ownership": "Single engine/weight bank; layerLOAD completes before COMPUTE; full weights retained across spatial tiles; every consumer ACK precedes tensor release"}


def compile_schedule(graph_path: str | Path = DEFAULT_GRAPH_PATH) -> dict[str, Any]:
    """Return metadata only; accepts only the hash-pinned five-graph bundle."""
    tables = load_graph_tables(graph_path)
    graphs = [_compile_graph(tables[name], index) for index, name in enumerate(GRAPH_IDS)]
    return {"schema": SCHEMA, "status": "DEVELOPMENT_METADATA_ONLY_NOT_EXECUTABLE_OR_PRODUCTION_EXPORT",
            "graph_revision": "R6-ANALYTIC-P2", "graph_sha256": FROZEN_GRAPH_SHA256,
            "compiler_source_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest(),
            "numeric_contract_revision": "C3; values/scales/overflow qualification absent",
            "count_definitions": {
                "requant_output_elements": "CONV-only per-output-channel RNE/clamp elements; rawS32 heads excluded",
                "input_scale_align_elements": "ADD-only: two input RNE rescale elements per output; common output units; no third output rescale",
                "lif_current_scale_elements": "LIF-only: one S8 current-to-S32 state-unit RNE element per real state cell",
                "total_RNE_elements": "Sum of CONV requant + ADD input rescale + LIF current rescale; element service count, not measured cycles",
                "fixed_means": "Positive half-up reductions are separately counted non-MAC elements; excluded from RNE totals"},
            "descriptor_widths": IR_WIDTHS, "descriptor_boundary": "Logical IR only; runtime physical ABI/address bindings remain open",
            "engine": {"PE": PE, "SIMD": SIMD, "physical_MAC_site_planning": 192,
                       "weight_bank_sets": 1, "native_SP_planning": 48, "banks_per_PE": BANKS_PER_PE,
                       "bank_rows": BANK_ROWS, "usable_word_bits": 32, "native_mode_bits": 36,
                       "usable_weight_capacity_bytes": BANK_ROWS * ROW_BYTES,
                       "ownership": "LOAD and COMPUTE exclusive, RELEASE/ABORT wait pending reply ACK; no weight ping-pong",
                       "weight_reply_bytes": ROW_BYTES, "mapping_timing_and_ports": "UNPROVED"},
            "buffer_envelope": {"activation_source_banks": 2, "activation_source_bytes_per_bank": SOURCE_BANK_BYTES,
                                "scratch_psum_and_output_disjoint_bytes": SCRATCH_BYTES,
                                "metadata_bytes": METADATA_BYTES, "persistent_state_max_bytes": P4_STATE_BYTES,
                                "boundary": "Logical capacity checks only; physical banking and reserved DDR binding required"},
            "graphs": graphs,
            "graph_concurrency": "All five are selectable definitions. Perception variants are mutually exclusive; at most one P4 state map and one weight set live",
            "closed_gates": ["trained weights and QAT scales absent", "bias/accumulator numeric bounds unproved",
                             "flatK/independentDW/packed-spike native formatter ports unproved",
                             "nonMAC/requant/DMA/stall cycles and 100MHz mapping unproved",
                             "preprocessing is separately pinned; stale proposal preprocessing prose is not a compiler input",
                             "no inference, HDL execution, quality/realtime/power claim or production package"]}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--graphs", type=Path, default=DEFAULT_GRAPH_PATH)
    parser.add_argument("--output", type=Path, required=True, help="Root-selected absolute fresh JSON path; parent must exist")
    args = parser.parse_args()
    _require(args.output.is_absolute() and args.output.parent.is_dir(), "Absolute existing output parent required")
    _require(not any(p.is_symlink() for p in (args.output, *args.output.parents)), "Symlink output path refused")
    result = compile_schedule(args.graphs)
    with args.output.open("x", encoding="utf-8") as output:
        json.dump(result, output, sort_keys=True, indent=2, allow_nan=False)
        output.write("\n")


if __name__ == "__main__":
    main()
