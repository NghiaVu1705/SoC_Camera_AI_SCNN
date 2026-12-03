"""Isolated stride-four pilot with train-time BN and a foldable FP32 graph.

This does not change the frozen SCNN graph or the v1 pilot. Forward returns
class-major raw channels [class_logit, dx_logit, dy_logit, log_width_grid,
log_height_grid] and a separate class-agnostic objectness logit. The caller
owns target masks, losses and decoding; this module cannot establish that
unannotated pixels are background. Grid units are four input pixels.

Seed Torch before construction. No data, training loop or download occurs.
to_fused_eval() copies the model and folds every Conv/BatchNorm pair using
running statistics; the original model is never put into eval or mutated.
Compression accepts only the resulting fused state, stores W8 coefficients
plus FP32 scales/biases, and restores FP32 operators. It is not integer
inference, a production export or a board-fit/quality qualification.
"""
from __future__ import annotations

from collections import OrderedDict
from collections.abc import Mapping
import copy
import math

import torch
from torch import Tensor, nn
from torch.nn import functional as F
from torch.nn.utils.fusion import fuse_conv_bn_eval


ARCHITECTURE_ID = "tiny_coarse_w12_bn_fpn_s4_4class_obj_v2"
CLASSES = ("motorcycle", "car", "truck", "person")
INPUT_SHAPE = (3, 384, 640)
OUTPUT_SHAPE = (4, 5, 96, 160)
OBJECTNESS_SHAPE = (1, 96, 160)
STRIDE = 4
HEATMAP_INITIAL_BIAS = -2.19
OBJECTNESS_INITIAL_BIAS = -4.0
COMPRESSION_SCHEMA = "EITS_TINYCNN_V2_W8_STORAGE_1"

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
    ("p2_project", ("refine_pw",), (36, 48, 80), (24, 48, 80), 1, 1, 1),
    ("p2_lateral", ("s2_pw",), (24, 96, 160), (24, 96, 160), 1, 1, 1),
    ("p2_dw", ("p2_add",), (24, 96, 160), (24, 96, 160), 3, 1, 24),
    ("p2_pw", ("p2_dw",), (24, 96, 160), (24, 96, 160), 1, 1, 1),
    ("head", ("p2_pw",), (24, 96, 160), (21, 96, 160), 1, 1, 1),
)


class TinyCoarseDetectorV2(nn.Module):
    """FP32 pilot; raw [N,4,5,96,160], objectness [N,1,96,160]."""

    architecture_id = ARCHITECTURE_ID
    classes = CLASSES
    input_shape = INPUT_SHAPE
    output_shape = OUTPUT_SHAPE
    objectness_shape = OBJECTNESS_SHAPE
    stride = STRIDE

    def __init__(self) -> None:
        super().__init__()
        self.is_fused = False
        for name, _, source, dest, kernel, stride, groups in _CONVS:
            conv = nn.Conv2d(source[0], dest[0], kernel, stride=stride,
                             padding=kernel // 2, groups=groups, bias=name == "head")
            if name == "head":
                nn.init.normal_(conv.weight, mean=0.0, std=0.01)
                self.head = conv
            else:
                nn.init.kaiming_normal_(conv.weight, mode="fan_in", nonlinearity="relu")
                setattr(self, name, nn.Sequential(OrderedDict([
                    ("conv", conv), ("bn", nn.BatchNorm2d(dest[0], eps=1e-5, momentum=0.1)),
                    ("relu", nn.ReLU()),
                ])))
        with torch.no_grad():
            self.head.bias.zero_()
            self.head.bias[:20].view(len(CLASSES), 5)[:, 0].fill_(HEATMAP_INITIAL_BIAS)
            self.head.bias[20].fill_(OBJECTNESS_INITIAL_BIAS)

    def forward(self, x: Tensor) -> tuple[Tensor, Tensor]:
        if x.ndim != 4 or tuple(x.shape[1:]) != INPUT_SHAPE or x.shape[0] < 1:
            raise ValueError(f"Expected nonempty NCHW input with CHW={INPUT_SHAPE}")
        if x.dtype != torch.float32:
            raise ValueError("The pilot executes FP32; W8 helpers encode storage only")
        if not torch.isfinite(x).all():
            raise ValueError("Input must be finite")
        x = self.stem(x)
        p2 = self.s2_pw(self.s2_dw(x))
        p3 = self.s3_pw(self.s3_dw(p2))
        x = self.s4_pw(self.s4_dw(p3))
        x = self.context_pw(self.context_dw(x))
        x = self.p4_project(x)
        lateral3 = self.p3_lateral(p3)
        x = F.interpolate(x, scale_factor=2, mode="nearest") + lateral3
        x = self.refine_pw(self.refine_dw(x))
        x = self.p2_project(x)
        lateral2 = self.p2_lateral(p2)
        x = F.interpolate(x, scale_factor=2, mode="nearest") + lateral2
        x = self.p2_pw(self.p2_dw(x))
        output = self.head(x)
        return output[:, :20].reshape(output.shape[0], *OUTPUT_SHAPE), output[:, 20:21]

    def set_objectness_prior(self, prior: float) -> None:
        """Set only the objectness bias from a caller-authorized prior in (0,1)."""
        if (isinstance(prior, bool) or not isinstance(prior, (int, float))
                or not math.isfinite(prior) or not 0 < prior < 1):
            raise ValueError("Objectness prior must be finite and strictly between 0 and 1")
        with torch.no_grad():
            self.head.bias[20].fill_(math.log(prior) - math.log1p(-prior))

    def to_fused_eval(self) -> TinyCoarseDetectorV2:
        """Copy and fold Conv→BN using stored running statistics, never live stats.

        The caller must establish representative running statistics from its
        authorized training data. This does not recalibrate them or certify
        quality. Works for dense, depthwise and pointwise convolutions alike.
        """
        result = copy.deepcopy(self).eval()
        if not result.is_fused:
            for name, *_ in _CONVS:
                if name == "head":
                    continue
                block = getattr(result, name)
                conv = fuse_conv_bn_eval(block.conv, block.bn)
                setattr(result, name, nn.Sequential(OrderedDict([
                    ("conv", conv), ("relu", nn.ReLU()),
                ])))
            result.is_fused = True
        result.eval()
        return result


def resource_ledger_v2() -> dict:
    """Exact batch-one conv counts; logical S8/S32 estimates, not native fit.

    BN parameters and runtime statistics disappear only in the fused eval
    model. Dense MAC counts include padding terms. PE12/SIMD16 issued counts
    additionally include lane padding but exclude all non-MAC/DDR/stall costs.
    Logical memory materializes intermediates without in-place aliasing and
    is not Torch FP32 runtime RAM or a physical banking allocation.
    """
    layers = []
    for name, sources, source, dest, kernel, stride, groups in _CONVS:
        if name in ("refine_dw", "p2_dw"):
            prefix = "p3" if name == "refine_dw" else "p2"
            upper = "p4_project" if prefix == "p3" else "p2_project"
            up = "p4_up" if prefix == "p3" else "p2_up"
            small = [source[0], source[1] // 2, source[2] // 2]
            layers.extend([
                {"name": up, "op": "nearest_upsample2x", "inputs": [upper],
                 "input_chw": small, "output_chw": list(source), "weight_count": 0,
                 "bias_count": 0, "useful_mac": 0, "issued_mac_pe12_simd16": 0,
                 "logical_output_bits": 8},
                {"name": prefix + "_add", "op": "add", "inputs": [up, prefix + "_lateral"],
                 "input_chw": list(source), "output_chw": list(source), "weight_count": 0,
                 "bias_count": 0, "useful_mac": 0, "issued_mac_pe12_simd16": 0,
                 "logical_output_bits": 8},
            ])
        terms = (source[0] // groups) * kernel * kernel
        weights = dest[0] * terms
        issued = math.ceil(dest[0] / 12) * math.ceil(terms / 16) * 192 * dest[1] * dest[2]
        layers.append({"name": name, "op": "conv2d", "inputs": list(sources),
                       "input_chw": list(source), "output_chw": list(dest),
                       "kernel_hw": [kernel, kernel], "stride_hw": [stride, stride],
                       "padding_tblr": [kernel // 2] * 4, "groups": groups,
                       "activation": "none" if name == "head" else "relu",
                       "weight_count": weights, "bias_count": dest[0],
                       "useful_mac": weights * dest[1] * dest[2],
                       "issued_mac_pe12_simd16": issued,
                       "logical_output_bits": 32 if name == "head" else 8})
    sizes, producer, last_use = {"input": math.prod(INPUT_SHAPE)}, {"input": -1}, {}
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
    issued = sum(layer["issued_mac_pe12_simd16"] for layer in layers)
    return {"schema": "EITS_TINYCNN_V2_RESOURCE_LEDGER_1", "architecture_id": ARCHITECTURE_ID,
            "input_chw": list(INPUT_SHAPE), "output_class_geometry_hw": list(OUTPUT_SHAPE),
            "objectness_output_chw": list(OBJECTNESS_SHAPE), "classes": list(CLASSES),
            "layers": layers, "weights": weights, "biases": biases,
            "parameters": weights + biases, "fused_parameters": weights + biases,
            "training_parameters": weights + 21 + 2 * (biases - 21),
            "batchnorm_affine_parameters": 2 * (biases - 21),
            "useful_mac_per_frame": macs, "issued_mac_per_frame_pe12_simd16": issued,
            "fp32_parameter_bytes": 4 * (weights + biases),
            "w8_weight_bytes": weights, "stored_fp32_bias_bytes": 4 * biases,
            "stored_fp32_scale_bytes": 4 * biases, "w8_tensor_payload_bytes": weights + 8 * biases,
            "estimated_int32_bias_bytes": 4 * biases,
            "estimated_requant_metadata_9bytes_per_channel": 9 * biases,
            "logical_raw_head_int32_bytes": sizes["head"],
            "logical_class_head_int32_bytes": math.prod(OUTPUT_SHAPE) * 4,
            "logical_objectness_head_int32_bytes": math.prod(OBJECTNESS_SHAPE) * 4,
            "logical_materialized_peak_bytes": peaks,
            "logical_materialized_read_write_bytes_per_frame": traffic,
            "assumed_192mac_100mhz_ideal_issued_compute_ms": issued / 192 / 100_000,
            "integer_execution": False, "native_fit_qualified": False, "quality_qualified": False,
            "limitations": ["Counts omit file-container overhead and allocator/bank/port waste.",
                            "Logical S8/S32 memory is a mapping estimate, not FP32 runtime RAM.",
                            "Ideal MAC time excludes non-MAC, DDR, utilization, decode, stalls and other tasks.",
                            "No SNN, rider/head association, RTL export or whole-chip qualification.",
                            "Objectness requires authorized supervision; unknown pixels are not background."]}


def _fused_state_shapes() -> OrderedDict:
    shapes = OrderedDict()
    for name, _, source, dest, kernel, _, groups in _CONVS:
        prefix = name if name == "head" else name + ".conv"
        shapes[prefix + ".weight"] = (dest[0], source[0] // groups, kernel, kernel)
        shapes[prefix + ".bias"] = (dest[0],)
    return shapes


def quantize_state_dict(state: Mapping[str, Tensor]) -> dict:
    """Encode only a v2 fused FP32 state into per-output-channel W8 storage.

    Fold BatchNorm first. Biases stay FP32. Zero point is 0, range [-127,127],
    rounding ties-to-even. All-zero channels use scale 1. This rejects v1 and
    unfused training states rather than silently dropping normalization.
    """
    expected = _fused_state_shapes()
    if not isinstance(state, Mapping) or set(state) != set(expected):
        raise ValueError("Expected v2 fused state keys; call to_fused_eval() before compression")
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
            "classes": list(CLASSES), "fused": True, "zero_point": 0, "qmin": -127,
            "qmax": 127, "integer_execution": False, "state": encoded}


def dequantize_state_dict(payload: Mapping) -> OrderedDict[str, Tensor]:
    """Validate W8 storage and return fresh CPU FP32 tensors for a fused model."""
    header = {"schema": COMPRESSION_SCHEMA, "architecture_id": ARCHITECTURE_ID,
              "classes": list(CLASSES), "fused": True, "zero_point": 0, "qmin": -127,
              "qmax": 127, "integer_execution": False}
    if not isinstance(payload, Mapping) or set(payload) != {*header, "state"}:
        raise ValueError("Invalid W8 payload fields")
    if any(type(payload[key]) is not type(value) or payload[key] != value for key, value in header.items()):
        raise ValueError("W8 payload identity/policy differs")
    expected = _fused_state_shapes()
    state = payload["state"]
    if not isinstance(state, Mapping) or set(state) != set(expected):
        raise ValueError("W8 state keys do not match the v2 fused detector")
    restored = OrderedDict()
    for name, shape in expected.items():
        entry, weight = state[name], name.endswith(".weight")
        fields = {"kind", "values", "scale"} if weight else {"kind", "values"}
        kind = "symmetric_per_output_channel_int8" if weight else "float32"
        if (not isinstance(entry, Mapping) or set(entry) != fields
                or type(entry.get("kind")) is not str or entry["kind"] != kind):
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
