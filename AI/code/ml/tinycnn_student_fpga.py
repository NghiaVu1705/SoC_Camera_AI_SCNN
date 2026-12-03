"""Separate primitive-oriented student candidate; existing fit graphs stay frozen.

Relative to TinyCNNStudent('depthwise'), replace only s4/s8/s16 dense 3x3
stride-two convolutions with depthwise 3x3 stride-two and pointwise 1x1.
The unchanged RGB stem is the sole dense 3x3. This removes three known
non-RGB dense-3x3 format requirements, but DOES NOT establish native frontend
support, integer/native equivalence, resource fit, timing or board quality.
"""
from __future__ import annotations

from collections import OrderedDict
import copy
import math

from torch import nn

from .tinycnn_student import (
    CLASSES, INPUT_SHAPE, OUTPUT_STRIDES, TinyCNNStudent,
    graph_spec as base_graph_spec,
)


VARIANT = "fpga_separable"
ARCHITECTURE_ID = "tiny_fcos_style_fpga_separable_p2p3_4class_signed_edges_v1"
_REPLACED = ("s4", "s8", "s16")


def graph_spec(variant: str = VARIANT, input_hw: tuple[int, int] = (384, 640)) -> list[dict]:
    """Preserve parent row ABI and names, adding three explicit DW boundaries."""
    if variant != VARIANT:
        raise ValueError("variant must be 'fpga_separable'")
    rows = []
    for original in base_graph_spec("depthwise", input_hw=input_hw):
        if original["id"] not in _REPLACED:
            rows.append(original)
            continue
        spatial = copy.deepcopy(original)
        channels = original["in_channels"]
        spatial_id = original["id"] + "_spatial"
        spatial.update(id=spatial_id, module_name=spatial_id,
                       parameter_prefix=spatial_id + ".conv", weight_module=spatial_id + ".conv",
                       out_channels=channels, groups=channels)
        spatial["output_chw"][0] = channels
        pointwise = copy.deepcopy(original)
        pointwise.update(inputs=[spatial_id], input_chw=list(spatial["output_chw"]),
                         kernel=1, stride=1, padding=0, groups=1)
        rows.extend((spatial, pointwise))
    return rows


def _conv_bn_relu(row):
    conv = nn.Conv2d(row["in_channels"], row["out_channels"], row["kernel"],
                     stride=row["stride"], padding=row["padding"], groups=row["groups"], bias=False)
    nn.init.kaiming_normal_(conv.weight, mode="fan_in", nonlinearity="relu")
    return nn.Sequential(OrderedDict([
        ("conv", conv), ("bn", nn.BatchNorm2d(row["out_channels"])),
        ("relu", nn.ReLU(inplace=False)),
    ]))


class TinyCNNFpgaStudent(TinyCNNStudent):
    """Same forward/features/folding/target ABI, distinct graph and state keys.

    Parent construction initializes the unchanged depthwise base. Only six
    replacement/new Conv-BN-ReLU blocks are then initialized. The caller's RNG
    is consumed without being reset; no pretrained weights or data are read.
    Heads retain the parent low class/quality priors and signed-edge geometry.
    Inherited forward and fused_copy execute/fold this candidate's own _spec.
    """
    def __init__(self, variant: str = VARIANT):
        if variant != VARIANT:
            raise ValueError("variant must be 'fpga_separable'")
        super().__init__("depthwise")
        self.variant = VARIANT
        self.architecture_id = ARCHITECTURE_ID
        self._spec = graph_spec()
        replacements = set(_REPLACED) | {name + "_spatial" for name in _REPLACED}
        for row in self._spec:
            if row["id"] in replacements:
                setattr(self, row["module_name"], _conv_bn_relu(row))

    def graph_spec(self, input_hw: tuple[int, int] = (384, 640)) -> list[dict]:
        return graph_spec(input_hw=input_hw)

    def resource_ledger(self) -> dict:
        return resource_ledger()


def resource_ledger(variant: str = VARIANT) -> dict:
    """Exact default-shape logical counts; unqualified PE12/SIMD16 floor.

    DW issue floor assumes independent input taps per PE, not demonstrated
    port/issue service. All graph edges are materialized for logical S8/S32
    memory accounting. These bytes are not Torch FP32 RAM or physical banks.
    """
    rows = graph_spec(variant)
    sizes = {"input": math.prod(INPUT_SHAPE)}
    produced = {"input": -1}
    last_use = {}
    traffic = 0
    for index, row in enumerate(rows):
        name = row["id"]
        channels, height, width = row["output_chw"]
        weights = biases = macs = cycles = 0
        if row["op"] == "conv2d":
            terms = row["in_channels"] // row["groups"] * row["kernel"] ** 2
            weights, biases = channels * terms, channels
            macs = weights * height * width
            if row["groups"] == row["in_channels"] == channels:
                cycles = math.ceil(channels / 12) * math.ceil(terms / 16) * height * width
            else:
                cycles = (row["groups"] * math.ceil((channels // row["groups"]) / 12)
                          * math.ceil(terms / 16) * height * width)
        sizes[name] = math.prod(row["output_chw"]) * row["logical_output_bits"] // 8
        produced[name] = index
        for source in row["inputs"]:
            last_use[source] = index
        traffic += sum(sizes[source] for source in row["inputs"]) + sizes[name]
        row.update(weight_count=weights, bias_count=biases, useful_mac=macs,
                   mac_issue_cycles_pe12_simd16=cycles, logical_output_bytes=sizes[name])
    for name in sizes:
        if name not in last_use:
            last_use[name] = len(rows)
    peak = max(sum(sizes[name] for name in sizes if produced[name] <= index <= last_use[name])
               for index in range(len(rows)))
    weights = sum(row["weight_count"] for row in rows)
    biases = sum(row["bias_count"] for row in rows)
    cycles = sum(row["mac_issue_cycles_pe12_simd16"] for row in rows)
    return {
        "schema": "EITS_TINYCNN_STUDENT_RESOURCE_LEDGER_1",
        "architecture_id": ARCHITECTURE_ID, "variant": VARIANT,
        "input_chw": list(INPUT_SHAPE), "classes": list(CLASSES),
        "output_strides": list(OUTPUT_STRIDES), "layers": rows,
        "weights": weights, "biases": biases, "fused_parameters": weights + biases,
        "training_parameters": weights + 18 + 2 * (biases - 18),
        "useful_mac_per_frame": sum(row["useful_mac"] for row in rows),
        "mac_issue_cycles_pe12_simd16": cycles,
        "assumed_192mac_100mhz_ideal_issued_compute_ms": cycles / 100_000,
        "w8_weight_bytes": weights, "estimated_int32_bias_bytes": 4 * biases,
        "estimated_requant_metadata_9bytes_per_channel": 9 * biases,
        "estimated_w8_s32bias_requant_bytes": weights + 13 * biases,
        "logical_raw_heads_int32_bytes": sizes["head2"] + sizes["head3"],
        "logical_materialized_peak_bytes": peak,
        "logical_materialized_read_write_bytes_per_frame": traffic,
        "integer_execution": False, "native_fit_qualified": False, "quality_qualified": False,
        "native_frontend_qualified": False,
        "limitations": [
            "Only a primitive-format hypothesis; frontend/ABI/native mapping require separate proof.",
            "Logical S8/S32 edge storage is not FP32 runtime RAM or physical bank allocation.",
            "Ideal MAC cycles omit non-MAC, requantization, DDR, stalls, decode and other tasks.",
            "Depthwise floor assumes independent input taps per PE; ports are not proved.",
            "No real-data training, SCNN replacement, quality or whole-chip qualification.",
        ],
    }
