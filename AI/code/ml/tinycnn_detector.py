"""Separate FP32 four-class detector pilot; no frozen SCNN graph is replaced.

The W12-like depthwise/pointwise trunk produces a stride-eight raw head.
For each class its channels are [heatmap_logit, dx_logit, dy_logit,
log_width_grid, log_height_grid]. Decoding/loss belongs to the pilot runner:
sigmoid(dx/dy) gives within-cell offsets and exp(log_width/height) gives grid
units. This module has no data loader, training loop, downloads or NMS.

Seed torch before construction for reproducible initialization. All model
operations are deterministic given parameters and the caller's Torch runtime
settings. The INT8 helper compresses weight storage only: dequantized inference
still executes floating-point operators; it is not an integer FPGA export.
"""
from __future__ import annotations

from collections import OrderedDict
from collections.abc import Mapping
import math

import torch
from torch import Tensor, nn
from torch.nn import functional as F


ARCHITECTURE_ID = "tiny_coarse_w12_fpn_s8_4class_v1"
CLASSES = ("motorcycle", "car", "truck", "person")
INPUT_SHAPE = (3, 384, 640)
OUTPUT_SHAPE = (4, 5, 48, 80)
STRIDE = 8
HEATMAP_INITIAL_BIAS = -2.19
COMPRESSION_SCHEMA = "EITS_TINYCNN_W8_STORAGE_1"

# name, input names, input CHW, output CHW, kernel, stride, groups
_CONVS = (
    ("stem", ("input",), (3, 384, 640), (12, 192, 320), 3, 2, 1),
    ("s2_dw", ("stem",), (12, 192, 320), (12, 96, 160), 3, 2, 12),
    ("s2_pw", ("s2_dw",), (12, 96, 160), (24, 96, 160), 1, 1, 1),
    ("s3_dw", ("s2_pw",), (24, 96, 160), (24, 48, 80), 3, 2, 24),
    ("s3_pw", ("s3_dw",), (24, 48, 80), (48, 48, 80), 1, 1, 1),
    ("s4_dw", ("s3_pw",), (48, 48, 80), (48, 24, 40), 3, 2, 48),
    ("s4_pw", ("s4_dw",), (48, 24, 40), (96, 24, 40), 1, 1, 1),
    ("context_dw", ("s4_pw",), (96, 24, 40), (96, 24, 40), 3, 1, 96),
    ("context_pw", ("context_dw",), (96, 24, 40), (96, 24, 40), 1, 1, 1),
    ("p4_project", ("context_pw",), (96, 24, 40), (24, 24, 40), 1, 1, 1),
    ("p3_lateral", ("s3_pw",), (48, 48, 80), (24, 48, 80), 1, 1, 1),
    ("refine_dw", ("p3_add",), (24, 48, 80), (24, 48, 80), 3, 1, 24),
    ("refine_pw", ("refine_dw",), (24, 48, 80), (36, 48, 80), 1, 1, 1),
    ("head", ("refine_pw",), (36, 48, 80), (20, 48, 80), 1, 1, 1),
)


class TinyCoarseDetector(nn.Module):
    """FP32 pilot, raw N x 4 x 5 x 48 x 80 output, class-major layout."""

    architecture_id = ARCHITECTURE_ID
    classes = CLASSES
    input_shape = INPUT_SHAPE
    output_shape = OUTPUT_SHAPE
    stride = STRIDE

    def __init__(self) -> None:
        super().__init__()
        for name, _, source, dest, kernel, stride, groups in _CONVS:
            setattr(self, name, nn.Conv2d(source[0], dest[0], kernel,
                                         stride=stride, padding=kernel // 2,
                                         groups=groups, bias=True))
        with torch.no_grad():
            self.head.bias.zero_()
            self.head.bias.view(len(CLASSES), 5)[:, 0].fill_(HEATMAP_INITIAL_BIAS)

    def forward(self, x: Tensor) -> Tensor:
        if x.ndim != 4 or tuple(x.shape[1:]) != INPUT_SHAPE or x.shape[0] < 1:
            raise ValueError(f"Expected nonempty NCHW input with CHW={INPUT_SHAPE}")
        if x.dtype != torch.float32:
            raise ValueError("The pilot executes FP32; INT8 helpers encode storage only")
        if not torch.isfinite(x).all():
            raise ValueError("Input must be finite")
        x = F.relu(self.stem(x))
        x = F.relu(self.s2_pw(F.relu(self.s2_dw(x))))
        p3 = F.relu(self.s3_pw(F.relu(self.s3_dw(x))))
        x = F.relu(self.s4_pw(F.relu(self.s4_dw(p3))))
        x = F.relu(self.context_pw(F.relu(self.context_dw(x))))
        x = F.relu(self.p4_project(x))
        lateral = F.relu(self.p3_lateral(p3))
        x = F.interpolate(x, scale_factor=2, mode="nearest") + lateral
        x = F.relu(self.refine_pw(F.relu(self.refine_dw(x))))
        return self.head(x).reshape(x.shape[0], *OUTPUT_SHAPE)


def resource_ledger() -> dict:
    """Exact logical counts for batch one; no native area/FPS qualification.

    MAC counts include padded convolution terms and exclude ReLU, ADD,
    upsampling, bias additions, decode, transfers and quantization. Memory
    uses materialized S8 intermediate tensors plus an S32 raw head, with no
    in-place storage: a proposal, not the memory consumption of FP32 Torch.
    """
    layers = []
    for name, sources, source, dest, kernel, stride, groups in _CONVS:
        weights = dest[0] * (source[0] // groups) * kernel * kernel
        layers.append({"name": name, "op": "conv2d", "inputs": list(sources),
                       "input_chw": list(source), "output_chw": list(dest),
                       "kernel_hw": [kernel, kernel], "stride_hw": [stride, stride],
                       "padding_tblr": [kernel // 2] * 4, "groups": groups,
                       "activation": "none" if name == "head" else "relu",
                       "weight_count": weights, "bias_count": dest[0],
                       "useful_mac": weights * dest[1] * dest[2],
                       "logical_output_bits": 32 if name == "head" else 8})
    index = next(i for i, layer in enumerate(layers) if layer["name"] == "refine_dw")
    layers[index:index] = [
        {"name": "p4_up", "op": "nearest_upsample2x", "inputs": ["p4_project"],
         "input_chw": [24, 24, 40], "output_chw": [24, 48, 80],
         "weight_count": 0, "bias_count": 0, "useful_mac": 0, "logical_output_bits": 8},
        {"name": "p3_add", "op": "add", "inputs": ["p4_up", "p3_lateral"],
         "input_chw": [24, 48, 80], "output_chw": [24, 48, 80],
         "weight_count": 0, "bias_count": 0, "useful_mac": 0, "logical_output_bits": 8},
    ]
    sizes = {"input": math.prod(INPUT_SHAPE)}
    producer, last_use = {"input": -1}, {}
    traffic = 0
    for position, layer in enumerate(layers):
        name = layer["name"]
        sizes[name] = math.prod(layer["output_chw"]) * layer["logical_output_bits"] // 8
        layer["logical_output_bytes"] = sizes[name]
        producer[name] = position
        for source in layer["inputs"]:
            last_use[source] = position
        traffic += sum(sizes[source] for source in layer["inputs"]) + sizes[name]
    last_use["head"] = len(layers)
    peaks = {"including_input": 0, "excluding_input": 0}
    for position in range(len(layers)):
        live = [name for name in sizes if producer[name] <= position <= last_use[name]]
        peaks["including_input"] = max(peaks["including_input"], sum(sizes[name] for name in live))
        peaks["excluding_input"] = max(peaks["excluding_input"], sum(sizes[name] for name in live if name != "input"))
    weights = sum(layer["weight_count"] for layer in layers)
    biases = sum(layer["bias_count"] for layer in layers)
    macs = sum(layer["useful_mac"] for layer in layers)
    return {"schema": "EITS_TINYCNN_RESOURCE_LEDGER_1", "architecture_id": ARCHITECTURE_ID,
            "input_chw": list(INPUT_SHAPE), "output_class_geometry_hw": list(OUTPUT_SHAPE),
            "classes": list(CLASSES), "layers": layers,
            "weights": weights, "biases": biases, "parameters": weights + biases,
            "useful_mac_per_frame": macs, "fp32_parameter_bytes": 4 * (weights + biases),
            "w8_weight_bytes": weights, "stored_fp32_bias_bytes": 4 * biases,
            "stored_fp32_scale_bytes": 4 * biases,
            "w8_tensor_payload_bytes": weights + 8 * biases,
            "estimated_int32_bias_bytes": 4 * biases,
            "estimated_requant_metadata_9bytes_per_channel": 9 * biases,
            "logical_raw_head_int32_bytes": sizes["head"],
            "logical_materialized_peak_bytes": peaks,
            "logical_materialized_read_write_bytes_per_frame": traffic,
            "assumed_192mac_100mhz_ideal_compute_ms": macs / 192 / 100_000,
            "integer_execution": False, "native_fit_qualified": False,
            "quality_qualified": False,
            "limitations": ["Byte counts omit file-container overhead and allocator/bank/port waste.",
                            "Logical S8/S32 activation memory is a future mapping estimate, not FP32 runtime RAM.",
                            "Ideal MAC time excludes utilization, non-MAC operations, DDR, decode and other tasks.",
                            "No SNN, rider/head, association, RTL export or whole-chip qualification."]}


def quantize_state_dict(state: Mapping[str, Tensor]) -> dict:
    """Return CPU W8 weights, per-output scales and unchanged FP32 biases.

    Symmetric signed range is [-127,127], zero point 0, ties-to-even rounding.
    A channel of all zeros uses scale 1. State keys/shapes must belong to this
    architecture; no input activation calibration or integer execution occurs.
    """
    expected = _state_shapes()
    if not isinstance(state, Mapping) or set(state) != set(expected):
        raise ValueError("State keys do not match the tiny detector")
    encoded = OrderedDict()
    for name, shape in expected.items():
        source = state[name]
        if not isinstance(source, Tensor) or tuple(source.shape) != shape or source.dtype != torch.float32:
            raise ValueError("State shape/dtype differs: " + name)
        value = source.detach().cpu().contiguous().clone()
        if not torch.isfinite(value).all():
            raise ValueError("Nonfinite state: " + name)
        if name.endswith(".weight"):
            maximum = value.abs().flatten(1).amax(dim=1)
            scale = torch.where(maximum == 0, torch.ones_like(maximum), maximum / 127)
            if not torch.isfinite(scale).all() or not (scale > 0).all():
                raise ValueError("Weight scale cannot be represented in FP32: " + name)
            quantized = torch.round(value / scale[:, None, None, None]).clamp(-127, 127).to(torch.int8)
            encoded[name] = {"kind": "symmetric_per_output_channel_int8", "values": quantized,
                             "scale": scale.clone()}
        else:
            encoded[name] = {"kind": "float32", "values": value}
    return {"schema": COMPRESSION_SCHEMA, "architecture_id": ARCHITECTURE_ID,
            "classes": list(CLASSES), "zero_point": 0, "qmin": -127, "qmax": 127,
            "integer_execution": False, "state": encoded}


def _state_shapes() -> OrderedDict:
    shapes = OrderedDict()
    for name, _, source, dest, kernel, _, groups in _CONVS:
        shapes[name + ".weight"] = (dest[0], source[0] // groups, kernel, kernel)
        shapes[name + ".bias"] = (dest[0],)
    return shapes


def dequantize_state_dict(payload: Mapping) -> OrderedDict[str, Tensor]:
    """Validate a W8-storage payload and restore a fresh CPU FP32 state dict."""
    header = {"schema": COMPRESSION_SCHEMA, "architecture_id": ARCHITECTURE_ID,
              "classes": list(CLASSES), "zero_point": 0, "qmin": -127, "qmax": 127,
              "integer_execution": False}
    if not isinstance(payload, Mapping) or set(payload) != {*header, "state"}:
        raise ValueError("Invalid W8 payload fields")
    if any(payload[key] != value for key, value in header.items()):
        raise ValueError("W8 payload identity/policy differs")
    expected = _state_shapes()
    state = payload["state"]
    if not isinstance(state, Mapping) or set(state) != set(expected):
        raise ValueError("W8 state keys do not match the tiny detector")
    restored = OrderedDict()
    for name, shape in expected.items():
        entry = state[name]
        weight = name.endswith(".weight")
        fields = {"kind", "values", "scale"} if weight else {"kind", "values"}
        kind = "symmetric_per_output_channel_int8" if weight else "float32"
        if not isinstance(entry, Mapping) or set(entry) != fields or entry.get("kind") != kind:
            raise ValueError("Invalid W8 entry: " + name)
        value = entry["values"]
        dtype = torch.int8 if weight else torch.float32
        if not isinstance(value, Tensor) or value.dtype != dtype or tuple(value.shape) != shape:
            raise ValueError("W8 entry shape/dtype differs: " + name)
        value = value.detach().cpu().contiguous().clone()
        if weight:
            scale = entry["scale"]
            if (not isinstance(scale, Tensor) or scale.dtype != torch.float32
                    or tuple(scale.shape) != (shape[0],)):
                raise ValueError("Invalid scale shape/dtype: " + name)
            scale = scale.detach().cpu().clone()
            if not torch.isfinite(scale).all() or not (scale > 0).all() or (value < -127).any():
                raise ValueError("Invalid scale or signed range: " + name)
            value = value.to(torch.float32) * scale[:, None, None, None]
        if not torch.isfinite(value).all():
            raise ValueError("Nonfinite restored state: " + name)
        restored[name] = value
    return restored
