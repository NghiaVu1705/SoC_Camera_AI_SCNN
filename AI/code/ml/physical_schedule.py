"""Derive hash-pinned R0 metadata and a separate conditional R1 proposal.

This compiler emits neither tensor values nor read stimulus. Its row allocations,
operator service descriptions and counts are a production-formatter proposal,
not an executable package, physical MMIO ABI or realtime upper bound. All
addresses are local to an unbound exclusive source-bank lease.
"""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path
from typing import Any


SCHEMA = "EITS_NEXT_PHYSICAL_SOURCE_SCHEDULE_METADATA_1"
REVISION = "M1B8-R0-1"
R1_REVISION = "M1B8-R1-1"
R1_STEM_POLICY = "R1_STEM_IMMUTABLE_FIVE_ROWS_PREFETCH_CANDIDATE"
FINITE_SCHEMA = "EITS_NEXT_FINITE_SCHEDULE_METADATA_1"
FINITE_SHA256 = "50c8aff29f70f47693fd55b33bd9117d7dc60b58fc07059ab9e8df4a401643e8"
GRAPH_SHA256 = "b3113a956dcb88a5441b7122f4b63429345c5fd14f6d8f50adb12a4cafedcda7"
DEFAULT_FINITE_PATH = Path(__file__).resolve().parents[2] / "data/manifests/finite_schedule_m1.json"
GRAPH_IDS = (
    "perception_coarse", "perception_shared_helmet_ablation", "helmet_roi96",
    "plate_roi128x192", "ocr_line32x160",
)
PE, SIMD = 12, 16
POOLS, UNITS_PER_POOL, ROWS_PER_UNIT, WORD_BITS = 2, 32, 1024, 16
POOL_BYTES = UNITS_PER_POOL * ROWS_PER_UNIT * WORD_BITS // 8
MAX_INPUT_BYTES = 16 * 1024 * 1024
MAX_OUTPUT_BYTES = 64 * 1024 * 1024
MAX_LAYERS, MAX_TILES, MAX_CHANNELS, MAX_DIMENSION = 64, 4096, 1024, 4096
NONCONV_OPS = {
    "add_requant_align", "nearest_upsample2x", "recurrent_lif",
    "mean_fixed_6x6", "height_mean_fixed2",
}
COUNT_KEYS = (
    "accepted_MAC_vector_issues", "source_read_issue_slots",
    "formatter_overhead_slots", "context_instances",
    "serial_context_command_slots", "serial_context_drain_slots",
    "conv_and_spike_candidate_slots_no_sink_stalls",
)


class PhysicalScheduleError(ValueError):
    """Invalid or unsupported frozen metadata; no output should be published."""


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise PhysicalScheduleError(message)


def _uint(value: Any, maximum: int, name: str, minimum: int = 0) -> int:
    _require(type(value) is int and minimum <= value <= maximum, f"Invalid {name}")
    return value


def _seq(value: Any, length: int, name: str) -> list[Any]:
    _require(type(value) is list and len(value) == length, f"Invalid {name}")
    return value


def _shape(value: Any) -> list[int]:
    a = _seq(value, 3, "CHW shape")
    return [_uint(a[0], MAX_CHANNELS, "channels", 1),
            _uint(a[1], MAX_DIMENSION, "height", 1),
            _uint(a[2], MAX_DIMENSION, "width", 1)]


def _ceil(n: int, d: int) -> int:
    return (n + d - 1) // d


def _unique_object(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
    result: dict[str, Any] = {}
    for key, value in pairs:
        _require(key not in result, "Duplicate JSON member")
        result[key] = value
    return result


def _counts() -> dict[str, int]:
    return dict.fromkeys(COUNT_KEYS, 0)


def _add_counts(target: dict[str, int], source: dict[str, int]) -> None:
    for key in COUNT_KEYS:
        target[key] = _uint(target[key] + source[key], (1 << 64) - 1, key)


def _source_segments(stripe: int, start: int, stop: int) -> list[dict[str, int]]:
    _require(0 <= start <= stop <= 4096, "Dense stripe allocation exceeds four native units")
    result = []
    cursor = start
    while cursor < stop:
        depth = cursor // ROWS_PER_UNIT
        end = min(stop, (depth + 1) * ROWS_PER_UNIT)
        result.append({"unit_within_pool": 4 * stripe + depth,
                       "row_start": cursor % ROWS_PER_UNIT,
                       "row_stop_exclusive": end - depth * ROWS_PER_UNIT})
        cursor = end
    return result


def _tail(bits: int, width: int) -> dict[str, Any]:
    per_word = WORD_BITS // bits
    live = width % per_word or per_word
    return {"row_elements_per_word": per_word, "last_word_live_elements": live,
            "last_word_live_bits_mask_u16": (1 << (live * bits)) - 1,
            "row_tail_requirement": "Unused bits/bytes of every row are zero-filled or masked before numeric use",
            "channel_tail_requirement": "Allocated missing channels are numeric zero; no uninitialized native read is semantic data"}


def _dense_layout(channels: int, hp: int, wp: int, bits: int,
                  input_indices: list[int]) -> dict[str, Any]:
    _require(bits in (1, 8), "Only row-aligned S8 or packed S1 sources supported")
    words_per_row = _ceil(wp * bits, WORD_BITS)
    cursors = [0] * 8
    inputs = []
    for input_ordinal, tensor_index in enumerate(input_indices):
        intervals = []
        bases = cursors.copy()
        footprint = 0
        for stripe in range(8):
            stripe_channels = max(0, _ceil(channels - stripe, 8))
            count = stripe_channels * hp * words_per_row
            start, stop = cursors[stripe], cursors[stripe] + count
            segments = _source_segments(stripe, start, stop)
            intervals.append({"stripe": stripe, "local_channels": stripe_channels,
                              "start_word": start, "stop_word_exclusive": stop,
                              "native_segments": segments})
            # Cursor allocation ensures every simultaneously live input interval
            # is disjoint, including physical row/channel padding.
            if inputs:
                _require(start >= inputs[-1]["stripe_intervals"][stripe]["stop_word_exclusive"],
                         "Overlapping physical ADD/source input intervals")
            cursors[stripe] = stop
            footprint += count * 2
        inputs.append({"input_ordinal": input_ordinal, "tensor_index": tensor_index,
                       "stripe_base_words": bases, "stripe_intervals": intervals,
                       "physical_allocated_bytes": footprint,
                       "compact_logical_payload_bytes": _ceil(channels * hp * wp * bits, 8),
                       "scale_identity": "Independent input scale binding required; shape equality is not scale equality"})
    allocated = sum(cursors) * 2
    _require(allocated <= POOL_BYTES, "Combined physical source allocations exceed one full source pool")
    return {"id": "DENSE8X4_ROW_ALIGNED_S8" if bits == 8 else "DENSE8X4_ROW_ALIGNED_S1",
            "semantic_bits": bits, "local_channel_slots": channels,
            "patch_hw": [hp, wp], "words_per_channel_row": words_per_row,
            "physical_allocated_bytes": allocated, "capacity_bytes": POOL_BYTES,
            "inputs": inputs, "tail": _tail(bits, wp),
            "selector_bounds": {"native_unit_within_pool": [0, 31], "native_row": [0, 1023],
                                "selected_element_bits": bits, "selected_bit_start": [0, 16 - bits]},
            "address_formula": {
                "stripe": "local_c%8",
                "word_in_stripe": "input.stripe_base_words[stripe]+((local_c//8)*Hp+ys)*words_per_channel_row+floor(xs*semantic_bits/16)",
                "unit_within_pool": "4*stripe+floor(word_in_stripe/1024)",
                "native_row": "word_in_stripe%1024",
                "selected_bit": "(xs*semantic_bits)%16",
                "selected_byte_S8": "xs%2" if bits == 8 else None,
                "absolute_unit": "lease.pool_index*32+unit_within_pool"},
            "logical_storage_relation": "Explicit gather/repack from compact logical CHW; physical row padding and stripe bases are not logical byte offsets"}


def _dw_layout(hp: int, wp: int, input_index: int) -> dict[str, Any]:
    words_per_row = _ceil(wp, 2)
    intervals = []
    allocated = 0
    for lane in range(PE):
        for parity in range(2):
            count = _ceil(hp - parity, 2) * words_per_row
            _require(count <= ROWS_PER_UNIT, "DW row-parity allocation exceeds native row address")
            intervals.append({"lane": lane, "row_parity": parity,
                              "unit_within_pool": 2 * lane + parity,
                              "row_start": 0, "row_stop_exclusive": count})
            allocated += count * 2
    _require(allocated <= POOL_BYTES, "DW allocation exceeds full source pool")
    return {"id": "DW12X2_ROW_PARITY_S8", "semantic_bits": 8,
            "local_channel_slots": PE, "patch_hw": [hp, wp],
            "words_per_channel_row": words_per_row,
            "physical_allocated_bytes": allocated, "capacity_bytes": POOL_BYTES,
            "inputs": [{"input_ordinal": 0, "tensor_index": input_index,
                        "native_intervals": intervals, "physical_allocated_bytes": allocated,
                        "compact_logical_payload_bytes": PE * hp * wp}],
            "unused_units_within_pool": list(range(24, 32)), "tail": _tail(8, wp),
            "selector_bounds": {"native_unit_within_pool": [0, 23], "native_row": [0, 1023],
                                "selected_element_bits": 8, "selected_byte": [0, 1]},
            "address_formula": {"unit_within_pool": "2*PE_index+(ys%2)",
                                "native_row": "floor(ys/2)*words_per_channel_row+floor(xs/2)",
                                "selected_byte": "xs%2",
                                "absolute_unit": "lease.pool_index*32+unit_within_pool"},
            "logical_storage_relation": "Exclusive local12-channel group lease; global channel_start is carried by the tile instance"}


def _tile_geometry(layer: dict[str, Any], tile: dict[str, Any], ordinal: int) -> tuple[int, int, int, int]:
    _require(tile["ordinal"] == ordinal, "Noncanonical tile ordinal")
    _, hi, wi = _shape(layer["input_shape_chw"])
    _, ho_total, wo_total = _shape(layer["output_shape_chw"])
    oy, ox = _seq(tile["output_yx"], 2, "output tile origin")
    oh, ow = _seq(tile["output_hw"], 2, "output tile size")
    _uint(oy, ho_total - 1, "output y"); _uint(ox, wo_total - 1, "output x")
    _uint(oh, 8, "output tile height", 1); _uint(ow, 16, "output tile width", 1)
    th, tw = min(8, ho_total), min(16, wo_total)
    expected_y = (ordinal // _ceil(wo_total, tw)) * th
    expected_x = (ordinal % _ceil(wo_total, tw)) * tw
    _require([oy, ox, oh, ow] == [expected_y, expected_x, min(th, ho_total - oy), min(tw, wo_total - ox)],
             "Tile raster or edge dimensions disagree")
    op = layer["op"]
    if "weight_bank" in layer:
        kh, kw = layer["kernel_hw"]; sh, sw = layer["stride_hw"]
        pt, _, pl, _ = layer["padding_tblr"]
        sy, sx = oy * sh - pt, ox * sw - pl
        hp, wp = (oh - 1) * sh + kh, (ow - 1) * sw + kw
    elif op == "nearest_upsample2x":
        sy, sx = oy // 2, ox // 2
        hp, wp = (oy + oh - 1) // 2 - sy + 1, (ox + ow - 1) // 2 - sx + 1
    elif op == "mean_fixed_6x6":
        sy, sx, hp, wp = 0, 0, 6, 6
    elif op == "height_mean_fixed2":
        sy, sx, hp, wp = 0, ox, 2, ow
    else:
        sy, sx, hp, wp = oy, ox, oh, ow
    _require(tile["source_origin_yx_signed"] == [sy, sx] and
             tile["source_patch_hw_including_zero_halo"] == [hp, wp], "Source patch geometry disagreement")
    _require(-32768 <= sy <= 32767 and -32768 <= sx <= 32767, "Source origin does not fit signed16")
    valid = [max(0, sy), min(hi, sy + hp), max(0, sx), min(wi, sx + wp)]
    halo = [max(0, -sy), max(0, sy + hp - hi), max(0, -sx), max(0, sx + wp - wi)]
    _require(valid[0] < valid[1] and valid[2] < valid[3] and
             tile["valid_source_rectangle_y0_y1_x0_x1"] == valid and
             tile["zero_halo_tblr"] == halo, "Invalid source rectangle or materialized zero halo")
    return oh, ow, hp, wp


def _formatter(layer: dict[str, Any], bits: int) -> dict[str, Any]:
    if "weight_bank" not in layer:
        return {"policy": "NON_MAC_SOURCE_LAYOUT_ONLY", "service_slots": None,
                "service_status": "UNKNOWN: source reads, RNE/reduction/state/write ports and stalls not scheduled"}
    cin = layer["input_shape_chw"][0]
    kh, kw = layer["kernel_hw"]; sh, sw = layer["stride_hw"]
    _require(sh in (1, 2) and sw in (1, 2), "Unsupported R0 stride")
    if layer["mode"] == "depthwise":
        _require(bits == 8 and [kh, kw] == [3, 3] and layer["weight_bank"]["k_blocks"] == 1,
                 "Unsupported DW R0 kernel")
        return {"policy": "R0_DW_IMMUTABLE_THREE_ROWS_BARRIER",
                "cache": "12 channels x3 immutable row registers; indexed9-tap window plus7 zero SIMD lanes per PE",
                "first_gather": "Ww read slots: top/bottom parity unit A/B, middle other parity unit A",
                "next_gather": "ceil(Ww/2) slots; one/two new rows for vertical stride1/2, two adjacent words per new-row unit viaA/B",
                "overhead_formula": "Ww+(Ho-1)*ceil(Ww/2)+2*Ho",
                "read_addresses_per_unit_per_clock_max": 2,
                "gather_MAC_overlap": False, "accepted_vectors_per_steady_clock": 1}
    _require(layer["mode"] in ("dense", "spike_projection"), "Unsupported dense/spike mode")
    if [kh, kw] == [1, 1]:
        _require([sh, sw] == [1, 1], "R0 pointwise expects stride1")
        return {"policy": "R0_POINTWISE_DIRECT_REGISTERED_VECTOR",
                "cache": "Native outputs feed registered16S8 vector directly; no additional word-cache stage",
                "startup_slots_per_instance": 2,
                "startup_edges": "Native read0, registered vectorpack1, first MAC acceptance2",
                "read_addresses_per_unit_per_clock_max": 2,
                "raw_read_bytes_per_full_vector_max": 32,
                "delivered_S8_bytes_per_vector": 16,
                "binary_expansion": "Select16 logical S1 bits and expand separately to16 S8 zero/one operands" if bits == 1 else None,
                "accepted_vectors_per_steady_clock": 1}
    if [kh, kw] == [3, 3] and cin <= 3:
        _require(bits == 8 and [sh, sw] == [2, 2], "Frozen stem R0 requires S8 stride2")
        return {"policy": "R0_STEM_IMMUTABLE_THREE_ROWS_BARRIER",
                "cache": "Cin x3 immutable row registers; indexed contiguous3-byte windows, then registered flat-K vectorpack",
                "first_gather": "ceil(3*Ww/2) read slots; each channel owns a stripe, A/B read two row words",
                "next_gather": "Ww read slots; retain bottom row, gather two new rows at vertical stride2",
                "overhead_formula": "ceil(3*Ww/2)+(Ho-1)*Ww+2*Ho",
                "read_addresses_per_unit_per_clock_max": 2,
                "gather_MAC_overlap": False, "accepted_vectors_per_steady_clock": 1}
    if [kh, kw] == [1, 5]:
        _require(bits == 8 and cin == 128 and [sh, sw] == [1, 1], "Only frozen OCR1x5 R0 supported")
        _require(layer["weight_bank"]["k_blocks"] == 40, "OCR flat-K block count mismatch")
        return {"policy": "R0_OCR_THREE_CHUNK_PREFETCH_CANDIDATE",
                "cache_chunks": 3, "channels_per_chunk": 8, "taps_per_channel": 5,
                "chunk_bytes": 40, "cache_bytes": 120,
                "carry": "Flat-K vector may cross40-byte chunk boundaries; preserve carry and pixel identity",
                "chunk_fetch": "One channel/stripe; phase0 A/B read first two aligned words, phase1 A reads third",
                "source_read_slots_per_output_pixel": 32,
                "accepted_vectors_per_output_pixel": 40,
                "startup_slots_per_instance": 4,
                "startup_edges": "Two native requests0/1, final chunk capture2, vectorpack3, first MAC acceptance4",
                "read_addresses_per_unit_per_clock_max": 2,
                "accepted_vectors_per_steady_clock": 1,
                "steady_claim": "Candidate only: three chunk credits, carry/next-pixel prefetch and native timing still need implementation proof"}
    raise PhysicalScheduleError("No R0 formatter for frozen convolution geometry")


def _tile_counts(layer: dict[str, Any], policy: str, oh: int, ow: int, wp: int) -> dict[str, int]:
    counts = _counts()
    if "weight_bank" not in layer:
        return counts
    kblocks = layer["weight_bank"]["k_blocks"]
    issues = oh * ow * kblocks
    ww = _ceil(wp, 2)
    if policy == "R0_DW_IMMUTABLE_THREE_ROWS_BARRIER":
        reads = ww + (oh - 1) * _ceil(ww, 2)
        overhead = reads + 2 * oh
    elif policy == "R0_STEM_IMMUTABLE_THREE_ROWS_BARRIER":
        reads = _ceil(3 * ww, 2) + (oh - 1) * ww
        overhead = reads + 2 * oh
    elif policy == "R0_OCR_THREE_CHUNK_PREFETCH_CANDIDATE":
        reads, overhead = 32 * oh * ow, 4
    else:
        _require(policy == "R0_POINTWISE_DIRECT_REGISTERED_VECTOR", "Invalid R0 count policy")
        reads, overhead = issues, 2
    counts.update(accepted_MAC_vector_issues=issues, source_read_issue_slots=reads,
                  formatter_overhead_slots=overhead, context_instances=1,
                  serial_context_command_slots=1, serial_context_drain_slots=6,
                  conv_and_spike_candidate_slots_no_sink_stalls=issues + overhead + 7)
    return counts


def _validate_port_construction(layer: dict[str, Any], layout: dict[str, Any],
                                formatter: dict[str, Any]) -> dict[str, Any]:
    """Check address allocations and bounded gather-phase multiplicities.

    This is an analytical metadata construction check. It does not enumerate
    clocked transactions, use tensor values or validate an RTL formatter.
    """
    seen_intervals: dict[int, list[tuple[int, int]]] = {}
    for item in layout["inputs"]:
        if "stripe_intervals" in item:
            segments = [s for stripe in item["stripe_intervals"] for s in stripe["native_segments"]]
        else:
            segments = item["native_intervals"]
        for segment in segments:
            unit = _uint(segment["unit_within_pool"], UNITS_PER_POOL - 1, "native unit")
            start = _uint(segment["row_start"], ROWS_PER_UNIT, "native interval start")
            stop = _uint(segment["row_stop_exclusive"], ROWS_PER_UNIT, "native interval endpoint")
            _require(start <= stop, "Reversed native allocation interval")
            for previous_start, previous_stop in seen_intervals.get(unit, []):
                _require(stop <= previous_start or start >= previous_stop, "Overlapping native live input regions")
            seen_intervals.setdefault(unit, []).append((start, stop))
    result = {"native_interval_bounds_checked": True, "live_input_disjointness_checked": True,
              "operator_gather_phases_checked": "weight_bank" in layer,
              "dynamic_credit_and_formatter_implementation_checked": False,
              "maximum_request_addresses_per_unit_per_clock": None}
    if "weight_bank" not in layer:
        return result
    policy = formatter["policy"]
    if policy == "R0_POINTWISE_DIRECT_REGISTERED_VECTOR":
        ci = layer["input_shape_chw"][0]
        peak = 0
        for first in range(0, ci, SIMD):
            stripe_counts = [0] * 8
            for channel in range(first, min(ci, first + SIMD)):
                stripe_counts[channel % 8] += 1
            peak = max(peak, max(stripe_counts))
        _require(peak <= 2, "Pointwise vector requires more than two read addresses per stripe")
        result["selected_operands_per_stripe_max"] = peak
    elif policy == "R0_STEM_IMMUTABLE_THREE_ROWS_BARRIER":
        ci = layer["input_shape_chw"][0]
        _require(len({c % 8 for c in range(ci)}) == ci, "Stem channels collide in a source stripe")
        result["read_words_per_channel_per_gather_clock_max"] = 2
    elif policy == "R0_DW_IMMUTABLE_THREE_ROWS_BARRIER":
        sh = layer["stride_hw"][0]
        _require(sh <= 2 and max(sum(1 for r in range(sh) if r % 2 == p) for p in range(2)) <= 1,
                 "DW refill assigns two fresh rows to the same parity unit")
        result["initial_same_parity_rows_per_unit"] = 2
        result["refill_words_per_new_row_per_clock_max"] = 2
    elif policy == "R0_OCR_THREE_CHUNK_PREFETCH_CANDIDATE":
        ci = layer["input_shape_chw"][0]
        for first in range(0, ci, 8):
            _require(len({c % 8 for c in range(first, min(ci, first + 8))}) == min(8, ci - first),
                     "OCR chunk channel stripe collision")
        _require(layout["patch_hw"][1] >= 5, "OCR window does not fit source patch")
        result["chunk_phase_read_words_per_stripe"] = [2, 1]
    else:
        raise PhysicalScheduleError("Unknown native gather policy")
    result["maximum_request_addresses_per_unit_per_clock"] = 2
    return result


def _channel_groups(layer: dict[str, Any], pointer: str) -> list[dict[str, Any]]:
    co = layer["output_shape_chw"][0]
    groups = _ceil(co, PE)
    bank = layer.get("weight_bank")
    if bank:
        _require(bank["output_channel_groups"] == groups, "Weight output-group count mismatch")
        kb = _uint(bank["k_blocks"], 64, "K block count", 1)
        terms = _uint(bank["k_terms"], 1024, "K terms", 1)
        _require(kb == _ceil(terms, SIMD) and bank["rows"] == groups * kb <= 512,
                 "Invalid weight row geometry")
        rows = bank["rows_metadata"]
        _require(len(rows) == groups * kb, "Weight row linkage incomplete")
    else:
        _require(layer["channel_groups"] == groups, "Non-MAC group count mismatch")
        kb = terms = 0
        rows = []
    result = []
    for group in range(groups):
        start = group * PE
        live = min(PE, co - start)
        blocks = []
        for k in range(kb):
            row = group * kb + k
            upstream = rows[row]
            valid_k = min(SIMD, terms - k * SIMD)
            _require(upstream["row"] == row and upstream["output_channel_group"] == group and
                     upstream["k_block"] == k and upstream["k_start"] == k * SIMD and
                     upstream["valid_k_terms"] == valid_k, "Weight row/K identity disagreement")
            _require(upstream["output_channels_by_pe"] == [start + p if start + p < co else None for p in range(PE)],
                     "Weight output-channel identity disagreement")
            blocks.append({"k_block_index": k, "k_start": k * SIMD,
                           "valid_k_terms": valid_k, "valid_SIMD_mask": (1 << valid_k) - 1,
                           "weight_native_row": row,
                           "finite_weight_row_pointer": f"{pointer}/weight_bank/rows_metadata/{row}",
                           "tail_requirement": "k>=K activation and weight are zero; missing outputPE weights/bias are deterministic zero"})
        result.append({"group_index": group, "output_channel_start": start,
                       "valid_output_channel_count": live,
                       "valid_output_PE_mask": (1 << live) - 1,
                       "k_blocks": blocks,
                       "k_order": "ky*kw+kx, channel independent perPE" if layer["mode"] == "depthwise" else
                                  "((input_channel*kh)+ky)*kw+kx; OIHW flat-K" if bank else None})
    return result


def _compile_layer(layer: dict[str, Any], index: int, graph_index: int,
                   tensors: dict[int, dict[str, Any]]) -> dict[str, Any]:
    pointer = f"/graphs/{graph_index}/layers/{index}"
    _require(layer["id"] == index, "Noncanonical layer identity")
    ci, _, _ = _shape(layer["input_shape_chw"])
    co, ho_total, wo_total = _shape(layer["output_shape_chw"])
    input_indices = layer["input_tensor_indices"]
    _require(type(input_indices) is list and len(input_indices) in (1, 2), "Invalid input count")
    _seq(layer["inputs"], len(input_indices), "input tensor names")
    source_tensors = []
    for ordinal, tensor_index in enumerate(input_indices):
        _uint(tensor_index, 65535, "tensor index")
        _require(tensor_index in tensors, "Missing input tensor")
        tensor = tensors[tensor_index]
        _require(tensor["shape_chw"] == layer["input_shape_chw"] and tensor["id"] == layer["inputs"][ordinal],
                 "Input tensor identity/shape mismatch")
        source_tensors.append(tensor)
    bits = source_tensors[0]["semantic_bits"]
    _require(bits in (1, 8) and all(t["semantic_bits"] == bits for t in source_tensors), "Unsupported input semantic bits")
    is_conv = "weight_bank" in layer
    _require(is_conv or layer["op"] in NONCONV_OPS, "Unsupported non-MAC operator")
    output_index = _uint(layer["output_tensor_index"], 65535, "output tensor index")
    _require(output_index in tensors and tensors[output_index]["shape_chw"] == layer["output_shape_chw"] and
             tensors[output_index]["id"] == layer["output"], "Output tensor identity/shape mismatch")
    if is_conv:
        kh, kw = _seq(layer["kernel_hw"], 2, "kernel dimensions")
        sh, sw = _seq(layer["stride_hw"], 2, "strides")
        pt, pb, pl, pr = _seq(layer["padding_tblr"], 4, "padding")
        for value in (kh, kw, sh, sw):
            _uint(value, 5, "kernel/stride", 1)
        for value in (pt, pb, pl, pr):
            _uint(value, 2, "padding")
        _, hi, wi = layer["input_shape_chw"]
        _require([(hi + pt + pb - kh) // sh + 1, (wi + pl + pr - kw) // sw + 1] == [ho_total, wo_total],
                 "Convolution output geometry disagreement")
        dw = layer["mode"] == "depthwise"
        _require(layer["groups"] == (ci if dw else 1) and (not dw or co == ci), "Convolution group geometry disagreement")
        _require(layer["weight_bank"]["k_terms"] == (kh * kw if dw else ci * kh * kw), "Convolution K geometry disagreement")
    if not is_conv:
        _require(bits == 8 and co == ci and len(input_indices) == (2 if layer["op"] == "add_requant_align" else 1),
                 "Non-MAC group/source shape mismatch")
    _require(len(input_indices) == 1 or not is_conv, "Multiple convolution source inputs unsupported")
    source_channels = PE if layer["mode"] == "depthwise" or not is_conv else ci
    buffers = layer["buffers"]
    _require(buffers["source_patch_channels_per_input"] == source_channels and
             buffers["source_bank_capacity_bytes"] == POOL_BYTES and buffers["source_banks"] == POOLS,
             "Frozen source capacity/channel envelope mismatch")
    _require(buffers["scratch_capacity_bytes"] == 65536 and
             buffers["psum_scratch_offset_bytes"] == 0 and
             buffers["output_scratch_offset_bytes"] == buffers["psum_bytes"] and
             buffers["psum_bytes"] + buffers["output_bytes"] <= 65536,
             "Frozen disjoint scratch envelope mismatch")
    formatter = _formatter(layer, bits)
    groups = _channel_groups(layer, pointer)
    tiles = layer["tiles"]
    expected_tiles = _ceil(ho_total, min(8, ho_total)) * _ceil(wo_total, min(16, wo_total))
    _require(type(tiles) is list and len(tiles) == expected_tiles <= MAX_TILES, "Invalid bounded tile count")
    _require(layer["tile_count_with_channel_groups"] == len(tiles) * len(groups), "Tile/group linkage incomplete")
    compiled_tiles = []
    totals = _counts()
    peak_physical = peak_cache = 0
    max_compact_per_input = 0
    for ordinal, tile in enumerate(tiles):
        oh, ow, hp, wp = _tile_geometry(layer, tile, ordinal)
        layout = (_dw_layout(hp, wp, input_indices[0]) if layer["mode"] == "depthwise" else
                  _dense_layout(source_channels, hp, wp, bits, input_indices))
        layout["construction_checks"] = _validate_port_construction(layer, layout, formatter)
        peak_physical = max(peak_physical, layout["physical_allocated_bytes"])
        compact = _ceil(source_channels * hp * wp * bits, 8)
        max_compact_per_input = max(max_compact_per_input, compact)
        cache = 0
        if formatter["policy"] == "R0_DW_IMMUTABLE_THREE_ROWS_BARRIER":
            cache = PE * 3 * _ceil(wp, 2) * 2
        elif formatter["policy"] == "R0_STEM_IMMUTABLE_THREE_ROWS_BARRIER":
            cache = ci * 3 * _ceil(wp, 2) * 2
        elif formatter["policy"] == "R0_OCR_THREE_CHUNK_PREFETCH_CANDIDATE":
            cache = 120
        peak_cache = max(peak_cache, cache)
        per_instance = _tile_counts(layer, formatter["policy"], oh, ow, wp)
        instances = []
        for group in groups:
            gi = group["group_index"]
            grouped_source = layer["mode"] == "depthwise" or not is_conv
            global_start = gi * PE if grouped_source else 0
            live_source = min(PE, ci - global_start) if grouped_source else ci
            _require(live_source > 0, "Empty source channel group")
            tensor_links = [{"tensor_index": t["index"], "tensor_id": t["id"],
                             "finite_tensor_pointer": f"/graphs/{graph_index}/tensors/{t['index']}",
                             "logical_CHW_element_bit_index": t["element_bit_index"],
                             "global_channel_start": global_start,
                             "valid_channel_count": live_source,
                             "allocated_local_channel_slots": source_channels,
                             "source_origin_yx_signed": tile["source_origin_yx_signed"],
                             "source_patch_hw": [hp, wp],
                             "physical_input_ordinal": n}
                            for n, t in enumerate(source_tensors)]
            instances.append({"tile_ordinal": ordinal, "channel_group_index": gi,
                              "channel_group_table_index": gi,
                              "physical_layout_tile_index": ordinal,
                              "source_tensor_links": tensor_links,
                              "counts": per_instance.copy() if is_conv else None,
                              "source_lease_scope": "EXCLUSIVE_TILE_AND_CHANNEL_GROUP" if grouped_source else "EXCLUSIVE_TILE_FULL_CIN_REUSABLE_ACROSS_OUTPUT_GROUPS",
                              "source_pool_index": "UNBOUND_0_OR_1; mode bit alone is not ownership",
                              "release": "Only after pending native returns and queued vector identities are drained/aborted; do not reinterpret stale data"})
            _add_counts(totals, per_instance)
        compiled_tiles.append({"finite_tile_pointer": f"{pointer}/tiles/{ordinal}",
                               "ordinal": ordinal, "output_yx": tile["output_yx"],
                               "output_hw": tile["output_hw"],
                               "source_origin_yx_signed": tile["source_origin_yx_signed"],
                               "zero_halo_tblr": tile["zero_halo_tblr"],
                               "valid_source_rectangle_y0_y1_x0_x1": tile["valid_source_rectangle_y0_y1_x0_x1"],
                               "physical_source_layout": layout,
                               "cache_data_bytes_excluding_vectors_and_metadata": cache,
                               "instances": instances})
    _require(max_compact_per_input == buffers["source_patch_max_bytes_per_input"] and
             max_compact_per_input * len(input_indices) == buffers["source_total_max_bytes"],
             "Frozen compact source footprint disagreement")
    if is_conv:
        _require(totals["accepted_MAC_vector_issues"] == layer["counts"]["ideal_arithmetic_cycles"],
                 "Accepted vector count differs from finite ideal arithmetic count")
    services = {"source_DDR_load_slots": None, "weight_load_slots": None,
                "RNE_service_slots": None, "non_MAC_execution_slots": None,
                "output_materialization_slots": None, "arbitration_and_sink_stall_bound_slots": None}
    return {"id": index, "name": layer["name"], "op": layer["op"], "mode": layer["mode"],
            "finite_layer_pointer": pointer, "input_shape_chw": layer["input_shape_chw"],
            "output_shape_chw": layer["output_shape_chw"],
            "input_tensor_indices": input_indices, "output_tensor_index": layer["output_tensor_index"],
            "logical_buffers_unchanged": buffers,
            "physical_source_peak_bytes": peak_physical,
            "cache_data_peak_bytes_excluding_vectors_and_metadata": peak_cache,
            "formatter": formatter, "channel_groups": groups, "tiles": compiled_tiles,
            "counts_conv_and_spike_only": totals,
            "finite_element_counts_not_cycles": layer["counts"], "unknown_services": services,
            "state_service": {"old_state": "Separate persistent S16 lease, full64x24x40 map; sourceS8 grouping does not establish state ports",
                              "current": "Separate per-channel S8-to-S32 RNE; widened33 update/clamp is not an S8 source-storage claim",
                              "thresholds": "Separate64 positiveS16 parameters; trained values absent",
                              "lifetime": "Exclusive every-frame state commit; abort/gap invalidates map; cold reads logical zero",
                              "service_slots": None} if layer["op"] == "recurrent_lif" else None,
            "patch_local_indexing": "Conv ys=py*sh+ky,xs=px*sw+kx; materialized zero halo already included, do not subtract padding again" if is_conv else
                                    "Source patch follows linked non-MAC operator geometry; operator execution/service remains unknown"}


def _r1_stem_tile(layer: dict[str, Any], source_tile: dict[str, Any],
                  physical_tile: dict[str, Any], ordinal: int) -> dict[str, Any]:
    """Describe only the exact C3 five-row stem shape, leaving R0 untouched.

    Geometry includes every raster edge and its materialized zero halo. An
    unsupported R0-valid shape retains the R0 result and has no R1 count claim.
    This arithmetic describes metadata; it creates no reads or tensor values.
    """
    oh, ow, hp, wp = _tile_geometry(layer, source_tile, ordinal)
    ci = layer["input_shape_chw"][0]
    bank = layer["weight_bank"]
    layout = physical_tile["physical_source_layout"]
    ww = layout["words_per_channel_row"]
    geometry = {"output_hw": [oh, ow], "source_patch_hw": [hp, wp],
                "input_channels": ci, "kernel_hw": layer["kernel_hw"],
                "stride_hw": layer["stride_hw"], "words_per_channel_row": ww,
                "semantic_bits": layout["semantic_bits"],
                "k_terms": bank["k_terms"], "k_blocks": bank["k_blocks"]}
    result = {"finite_tile_pointer": physical_tile["finite_tile_pointer"],
              "tile_ordinal": ordinal, "output_yx": source_tile["output_yx"],
              "geometry_checked_from_linked_finite_descriptor": geometry,
              "support_status": "UNSUPPORTED_R1_SHAPE",
              "counts_per_context": None, "counts_conv_and_spike_only": None,
              "semantic_cache_data_bytes_excluding_vectors_and_metadata": None}
    supported = (layer["mode"] == "dense" and ci in (1, 3) and
                 layer["kernel_hw"] == [3, 3] and layer["stride_hw"] == [2, 2] and
                 [oh, ow, hp, wp, ww] == [8, 16, 17, 33, 17] and
                 layout["id"] == "DENSE8X4_ROW_ALIGNED_S8" and
                 layout["semantic_bits"] == 8 and layout["local_channel_slots"] == ci and
                 len(layout["inputs"]) == 1 and bank["k_terms"] == ci * 9 and
                 bank["k_blocks"] == _ceil(ci * 9, SIMD))
    if not supported:
        result["unsupported_reason"] = "Five-row policy requires the exact frozen S8 Cin1/3, 8x16 stride2 stem with 17x33 patch and Ww17"
        return result
    # The approved fixed decoder addresses channel c in stripe c/depth0. Check
    # all live channels against the already constructed native allocation.
    source = layout["inputs"][0]
    for channel in range(ci):
        stripe = source["stripe_intervals"][channel]
        if not (source["stripe_base_words"][channel] == 0 and
                stripe["local_channels"] == 1 and stripe["start_word"] == 0 and
                stripe["stop_word_exclusive"] == hp * ww and
                stripe["native_segments"] == [{"unit_within_pool": 4 * channel,
                                                "row_start": 0,
                                                "row_stop_exclusive": hp * ww}]):
            result["unsupported_reason"] = "Five-row policy requires unshifted channel stripes in native depth0"
            return result
    r0_counts = _tile_counts(layer, "R0_STEM_IMMUTABLE_THREE_ROWS_BARRIER", oh, ow, wp)
    cold_gather = _ceil(3 * ww, 2)
    startup = cold_gather + 2
    row_gap = max(0, ww + 2 - ow * bank["k_blocks"])
    row_gaps = oh - 1
    overhead = startup + row_gaps * row_gap
    counts = r0_counts.copy()
    counts["formatter_overhead_slots"] = overhead
    counts["conv_and_spike_candidate_slots_no_sink_stalls"] = (
        counts["accepted_MAC_vector_issues"] + overhead +
        counts["serial_context_command_slots"] + counts["serial_context_drain_slots"])
    totals = _counts()
    for instance in physical_tile["instances"]:
        _require(instance["counts"] == r0_counts, "R1/R0 stem context linkage disagreement")
        _add_counts(totals, counts)
    result.update(support_status="SUPPORTED_CONDITIONAL_PROPOSAL",
                  counts_per_context=counts, counts_conv_and_spike_only=totals,
                  context_instances=len(physical_tile["instances"]),
                  cold_gather_read_issue_slots=cold_gather,
                  startup_slots_per_context=startup,
                  nonfinal_output_rows=row_gaps,
                  row_gap_slots_per_nonfinal_row=row_gap,
                  overhead_formula="ceil(3*Ww/2)+2+(Ho-1)*max(0,Ww+2-Ow*Kblocks)",
                  semantic_cache_data_bytes_excluding_vectors_and_metadata=ci * 5 * ww * 2,
                  fixed_three_channel_cache_allocation_bytes=3 * 5 * ww * 2)
    return result


def _r1_five_row_proposal(source_graphs: list[dict[str, Any]],
                          physical_graphs: list[dict[str, Any]]) -> dict[str, Any]:
    """Return separate proposal counts; never mutate R0 graphs or definitions."""
    proposals = []
    for source_graph, physical_graph in zip(source_graphs, physical_graphs):
        totals = _counts()
        layers = []
        graph_supported = True
        peak_semantic_cache = peak_fixed_cache = 0
        for source_layer, physical_layer in zip(source_graph["layers"], physical_graph["layers"]):
            layer_result = {"id": physical_layer["id"],
                            "finite_layer_pointer": physical_layer["finite_layer_pointer"],
                            "r0_physical_layer_pointer": physical_layer["finite_layer_pointer"],
                            "policy": physical_layer["formatter"]["policy"],
                            "support_status": "R0_UNCHANGED",
                            "counts_conv_and_spike_only": physical_layer["counts_conv_and_spike_only"].copy(),
                            "semantic_cache_data_peak_bytes_excluding_vectors_and_metadata": physical_layer["cache_data_peak_bytes_excluding_vectors_and_metadata"],
                            "fixed_cache_allocation_peak_bytes_excluding_vectors_and_metadata": (
                                PE * 3 * 17 * 2 if physical_layer["formatter"]["policy"] == "R0_DW_IMMUTABLE_THREE_ROWS_BARRIER"
                                else physical_layer["cache_data_peak_bytes_excluding_vectors_and_metadata"]),
                            "fixed_allocation_basis": "DW prototype reserves twelve lanes x three 34-byte rows; OCR120 is an unimplemented declared policy, and zero excludes vector/metadata storage"}
            if physical_layer["formatter"]["policy"] == "R0_STEM_IMMUTABLE_THREE_ROWS_BARRIER":
                tile_results = [_r1_stem_tile(source_layer, source_tile, physical_tile, ordinal)
                                for ordinal, (source_tile, physical_tile) in enumerate(
                                    zip(source_layer["tiles"], physical_layer["tiles"]))]
                supported = all(t["support_status"] == "SUPPORTED_CONDITIONAL_PROPOSAL" for t in tile_results)
                layer_result.update(policy=R1_STEM_POLICY, tiles=tile_results,
                                    fixed_allocation_basis="Stem prototype reserves three channels x five 34-byte rows in both RGB and gray modes",
                                    support_status="SUPPORTED_CONDITIONAL_PROPOSAL" if supported else "UNSUPPORTED_R1_SHAPE",
                                    counts_conv_and_spike_only=None,
                                    semantic_cache_data_peak_bytes_excluding_vectors_and_metadata=None,
                                    fixed_cache_allocation_peak_bytes_excluding_vectors_and_metadata=None)
                if supported:
                    layer_counts = _counts()
                    for tile in tile_results:
                        _add_counts(layer_counts, tile["counts_conv_and_spike_only"])
                    layer_result["counts_conv_and_spike_only"] = layer_counts
                    layer_result["semantic_cache_data_peak_bytes_excluding_vectors_and_metadata"] = max(
                        t["semantic_cache_data_bytes_excluding_vectors_and_metadata"] for t in tile_results)
                    layer_result["fixed_cache_allocation_peak_bytes_excluding_vectors_and_metadata"] = max(
                        t["fixed_three_channel_cache_allocation_bytes"] for t in tile_results)
                else:
                    graph_supported = False
            layers.append(layer_result)
            if layer_result["counts_conv_and_spike_only"] is not None:
                _add_counts(totals, layer_result["counts_conv_and_spike_only"])
                peak_semantic_cache = max(peak_semantic_cache, layer_result["semantic_cache_data_peak_bytes_excluding_vectors_and_metadata"])
                peak_fixed_cache = max(peak_fixed_cache, layer_result["fixed_cache_allocation_peak_bytes_excluding_vectors_and_metadata"])
        if graph_supported:
            for key in COUNT_KEYS:
                if key not in ("formatter_overhead_slots", "conv_and_spike_candidate_slots_no_sink_stalls"):
                    _require(totals[key] == physical_graph["counts_conv_and_spike_only"][key],
                             "R1 changed a non-overhead R0 count")
        proposals.append({"graph_index": physical_graph["graph_index"], "id": physical_graph["id"],
                          "finite_graph_pointer": physical_graph["finite_graph_pointer"],
                          "r0_physical_graph_pointer": physical_graph["finite_graph_pointer"],
                          "support_status": "SUPPORTED_CONDITIONAL_PROPOSAL" if graph_supported else "UNSUPPORTED_R1_SHAPE",
                          "layers": layers,
                          "counts_conv_and_spike_only": totals if graph_supported else None,
                          "semantic_cache_data_peak_bytes_excluding_vectors_and_metadata": peak_semantic_cache if graph_supported else None,
                          "fixed_cache_allocation_peak_bytes_excluding_vectors_and_metadata": peak_fixed_cache if graph_supported else None,
                          "physical_source_peak_bytes_unchanged": physical_graph["physical_source_peak_bytes"],
                          "job_upper_bound_slots": None})
    return {"revision": R1_REVISION, "baseline_revision": REVISION,
            "policy": R1_STEM_POLICY,
            "status": "CONDITIONAL_METADATA_PROPOSAL_NOT_ACTIVE_OR_QUALIFIED",
            "finite_sha256": FINITE_SHA256,
            "unsupported_shape_policy": "R0 remains available; an unsupported stem has no R1 graph count or cache claim",
            "count_definitions": {
                "accepted_MAC_vector_issues": "Identical to R0 for every supported graph",
                "source_read_issue_slots": "Identical native read opportunities to R0; only the gather/issue overlap changes",
                "formatter_overhead_slots": "R1 stem cold gather+2 startup and seven conditional row gaps; all other operator overhead uses R0 unchanged",
                "conv_and_spike_candidate_slots_no_sink_stalls": "Accepted vectors +conditional formatter overhead +unchanged7 per context; not active qualified job service or an upper bound"},
            "overlap_conditions": {
                "ready": "Continuous MAC sink ready; arbitrary backpressure is not charged or bounded",
                "prefetch": "Two spare immutable rows are reserved; first accepted block starts the next two-row gather",
                "rotation": "Retain current three rows through final pixel/block ACK and wait for complete future capture; no pinned-row overwrite",
                "next_vector": "Future-ready rotation fills on old-row final ACK; otherwise drain/capture/fill accounts for the row gap",
                "context": "No OC-group reuse or context overlap credited; command1+drain6 remains unchanged"},
            "graphs": proposals,
            "unknown_services": {"source_DDR_load_slots": None, "weight_load_slots": None,
                                 "RNE_service_slots": None, "non_MAC_execution_slots": None,
                                 "LIF_state_service_slots": None, "output_materialization_slots": None,
                                 "arbitration_and_sink_stall_bound_slots": None},
            "job_upper_bound_slots": None,
            "qualification": "Requires exact source/native/cache timing, ownership, functional DV, weights/RNE/DDR/non-MAC/output/stall qualification; metadata creates no executable schedule or numeric oracle"}


def compile_physical_schedule(finite_path: str | Path = DEFAULT_FINITE_PATH) -> dict[str, Any]:
    """Return deterministic metadata, accepting only the exact pinned finite IR."""
    path = Path(finite_path)
    _require(path.is_absolute() and path.is_file() and not path.is_symlink(), "Absolute regular finite input required")
    with path.open("rb") as source:
        raw = source.read(MAX_INPUT_BYTES + 1)
    _require(len(raw) <= MAX_INPUT_BYTES, "Finite input exceeds bounded size")
    digest = hashlib.sha256(raw).hexdigest()
    _require(digest == FINITE_SHA256, "Finite source SHA differs from the frozen M1B8 input")
    data = json.loads(raw, object_pairs_hook=_unique_object)
    _require(data["schema"] == FINITE_SCHEMA and data["graph_sha256"] == GRAPH_SHA256,
             "Finite schema or frozen graph identity mismatch")
    _require(data["engine"]["PE"] == PE and data["engine"]["SIMD"] == SIMD,
             "Fixed PE12/SIMD16 engine mismatch")
    envelope = data["buffer_envelope"]
    _require(envelope["activation_source_banks"] == POOLS and
             envelope["activation_source_bytes_per_bank"] == POOL_BYTES and
             envelope["scratch_psum_and_output_disjoint_bytes"] == 65536 and
             envelope["metadata_bytes"] == 16384 and envelope["persistent_state_max_bytes"] == 122880,
             "Frozen capacity envelope mismatch")
    source_graphs = _seq(data["graphs"], len(GRAPH_IDS), "five graph definitions")
    graphs = []
    for gi, graph in enumerate(source_graphs):
        _require(graph["graph_index"] == gi and graph["id"] == GRAPH_IDS[gi], "Graph order/identity mismatch")
        source_layers = graph["layers"]
        _require(type(source_layers) is list and 1 <= len(source_layers) <= MAX_LAYERS, "Invalid bounded layer count")
        source_tensors = graph["tensors"]
        _require(type(source_tensors) is list and 1 <= len(source_tensors) <= MAX_LAYERS + 1, "Invalid tensor count")
        tensors = {}
        for tensor_ordinal, tensor in enumerate(source_tensors):
            ti = _uint(tensor["index"], 65535, "tensor index")
            _require(ti == tensor_ordinal and ti not in tensors, "Noncanonical or duplicate tensor index")
            _shape(tensor["shape_chw"])
            tensors[ti] = tensor
        layers = [_compile_layer(layer, li, gi, tensors) for li, layer in enumerate(source_layers)]
        totals = _counts()
        for layer in layers:
            _add_counts(totals, layer["counts_conv_and_spike_only"])
        _require(totals["accepted_MAC_vector_issues"] == graph["counts"]["ideal_arithmetic_cycles"],
                 "Graph accepted vector sum disagrees with finite IR")
        graphs.append({"graph_index": gi, "id": graph["id"], "finite_graph_pointer": f"/graphs/{gi}",
                       "layers": layers, "counts_conv_and_spike_only": totals,
                       "physical_source_peak_bytes": max(l["physical_source_peak_bytes"] for l in layers),
                       "cache_data_peak_bytes_excluding_vectors_and_metadata": max(l["cache_data_peak_bytes_excluding_vectors_and_metadata"] for l in layers),
                       "finite_element_counts_not_cycles": graph["counts"],
                       "persistent_state_unchanged": graph["persistent_state"],
                       "job_upper_bound_slots": None})
    return {"schema": SCHEMA, "revision": REVISION,
            "status": "PRODUCTION_METADATA_DERIVATION_ONLY_NOT_EXECUTABLE_OR_QUALIFIED",
            "source_identity": {"finite_schema": FINITE_SCHEMA, "finite_sha256": digest,
                                "finite_bytes": len(raw), "graph_sha256": GRAPH_SHA256,
                                "graph_revision": data["graph_revision"],
                                "numeric_contract_revision": data["numeric_contract_revision"],
                                "finite_compiler_source_sha256": data["compiler_source_sha256"],
                                "physical_compiler_source_sha256": hashlib.sha256(Path(__file__).read_bytes()).hexdigest()},
            "buffer_envelope_unchanged": envelope,
            "native_source_topology": {"pools": POOLS, "units_per_pool": UNITS_PER_POOL,
                                       "total_DPB_units": POOLS * UNITS_PER_POOL,
                                       "native_mode": "DPB1024x16, READ_MODE0/1=0, WRITE_MODE0/1=00, common clock, SYNC output reset",
                                       "capacity_bytes_per_pool": POOL_BYTES,
                                       "total_capacity_bytes": POOLS * POOL_BYTES,
                                       "read_ports_per_unit": 2, "native_row_bits": 10,
                                       "read_AD": "{row10,4'b0000}",
                                       "write_AD": "{row10,2'b00,byte_enable2}; fullword byte_enable=11",
                                       "mode_construction": "LOAD Awrite/Bdisabled; COMPUTE A/Breadonly; externally validated exclusive lease required",
                                       "reset": "Reset does not initialize memory array; validity comes from lease/load/pending identity"},
            "source_load_contract": {"patch_local": "Global coordinate=linked signed source origin+patch-local coordinate; zero halo is materialized once",
                                     "valid_rectangle": "Only linked global valid rectangle is read from tensor storage; halo is numeric zero, never an out-of-bounds DDR read",
                                     "repack": "Compact logical CHW S8/S1 is explicitly gathered into row-aligned physical words; preserve LSB order within packedS1 rows",
                                     "tails": "Initialize/mask row padding and missing channel slots; native contents outside validated allocation are never semantic data",
                                     "binding": "DMA/loader, exclusive bank lease and generation validation are absent/unqualified"},
            "context_policy": {"scope": "Every convolution/packed-spike tile x output-channel-group",
                               "command_slots_per_instance": 1, "serial_drain_slots_per_instance": 6,
                               "total_slots_per_instance": 7,
                               "basis": "Current five-stage dot plus PE result/aggregate ACK; proposal must be rebound to frozen public latency/ABI",
                               "overlap": "No overlap credited; output ready assumed continuously available",
                               "non_MAC": "No MAC context cost charged; actual non-MAC service is unknown"},
            "response_credit_policy": {"candidate_reserved_vector_credits_min": 3,
                                       "assumed_read_to_registered_vector_distance_slots": 2,
                                       "rule": "Reserve space before CE including pending returns; stop reads/admission on exhausted credits; immutable vector/tag until ACK",
                                       "identity": "Each return/cache/chunk carries lease generation, graph/layer/tile/channel-group/input/pixel/K identity; stale/aborted identity cannot publish data",
                                       "qualification": "Buffer/control implementation and sink-service bound unproved; OCR chunks need independent credits/carry"},
            "count_definitions": {"accepted_MAC_vector_issues": "Frozen physical12PE xSIMD16 vectors, including padded lanes and packed-spike projection",
                                  "source_read_issue_slots": "Native source request-clock opportunities; pointwise/OCR reads overlap issue stream, do not add this column again",
                                  "formatter_overhead_slots": "R0 barrier/startup gaps; excludes serial context/drain and all unknown services",
                                  "conv_and_spike_candidate_slots_no_sink_stalls": "accepted vectors +formatter overhead +7 per context instance; not whole-job cycles or upper bound"},
            "validation": {"input_identity": "Exact SHA enforced before JSON interpretation",
                           "bounds": "Bounded graphs/layers/tiles/shapes; native allocation endpoints within32units x1024rows; physical padding included",
                           "port_construction": "Per-operator gather phase uses at most2 read addresses/unit/clock; dense pointwise16 channels≤2/stripe; stemCin≤3; DW rows use parity; OCR8 channels one/stripe",
                           "physical_disjointness": "Every dense input has independently checked stripe cursor intervals; DW lane/parity units disjoint",
                           "not_validation": "No trained values, numerical inference, HDL reads/stimulus, simulation, timing or functional qualification"},
            "graphs": graphs, "graph_concurrency_unchanged": data["graph_concurrency"],
            "policy_proposals": {"R1_five_row_stem": _r1_five_row_proposal(source_graphs, graphs)},
            "closed_gates": ["production formatter/cache/credits and exact native service not implemented or qualified",
                             "native timing/fullchip fit/CDC and source ownership protocols unqualified",
                             "DDR/weights/RNE/non-MAC/output/arbitration/sink stalls remain unknown; no job upper bound",
                             "trained weights/scales/bias/overflow/QAT and quality metrics absent or unqualified",
                             "no runtime descriptor/MMIO/physical DDR ABI or executable package",
                             "metadata only; no numerical oracle, HDL stimuli, functional execution or golden model"]}


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--finite", type=Path, default=DEFAULT_FINITE_PATH)
    parser.add_argument("--output", type=Path, required=True,
                        help="Root-selected absolute fresh JSON path; existing nonsymlink parent required")
    args = parser.parse_args()
    try:
        _require(args.output.is_absolute() and args.output.parent.is_dir(), "Absolute existing output parent required")
        _require(not any(p.is_symlink() for p in (args.output, *args.output.parents)), "Symlink output path refused")
        result = compile_physical_schedule(args.finite)
        encoded = (json.dumps(result, sort_keys=True, indent=2, allow_nan=False) + "\n").encode("utf-8")
        _require(len(encoded) <= MAX_OUTPUT_BYTES, "Physical metadata exceeds bounded output size")
        # Exclusive creation: preserve any existing manifest and do not create
        # directories, auxiliary reports, hidden traces or temporary outputs.
        with args.output.open("xb") as output:
            output.write(encoded)
    except (PhysicalScheduleError, OSError, KeyError, TypeError, json.JSONDecodeError) as error:
        parser.exit(2, f"physical schedule rejected: {error}\n")


if __name__ == "__main__":
    main()
