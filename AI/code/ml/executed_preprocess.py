"""Package3 integer pixel execution, synthetic HOST scope only.

Owner Round2 designates the unchanged coarse RGB8, P0 and half-open ROI
sources as read-only oracles. This independent implementation does not call
them. RGB565 and pixel x2 are outside this contract. Package1 declarations
remain immutable; only this package's receipts record executed preprocessing.
No file decoder, media loader, calibration, training or hardware is provided.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
from pathlib import Path

import numpy as np

ROOT = Path(__file__).resolve().parents[2]
STATUS = "EXECUTED_SYNTHETIC_ORACLE_SCOPE"
ORACLE_PINS = {
    "scripts/coarse_pixel_reference.py": "3da0a6ea82867fb589aff9052669cae406630bef3ac74bd966e255c622141579",
    "software/ml/preprocess.py": "17f57b1806e06fa75c09f3abfd321b075afb70b92dc95ae68ebc10d4e1f0d989",
    "software/ml/scnn_dataset.py": "d1fd9bbc9269d720972aa6e19cec44109f3da4f51acb310ab43941b507f38859",
}
CANONICALIZATION = {
    "encoding": "UTF-8", "sort_keys": True, "separators": [",", ":"],
    "ensure_ascii": True, "allow_nan": False,
    "digest": "SHA-256 of the complete object; no fields excluded; digest stored externally",
}


class PreprocessError(ValueError):
    """A pixel/geometry/package admission failure; no partial result exists."""


@dataclass(frozen=True)
class RGB8Frame:
    payload: bytes
    width: int
    height: int


@dataclass(frozen=True)
class ExecutedPreprocess:
    """Owned immutable byte snapshots; array properties cannot become writable."""
    shape_chw: tuple[int, int, int]
    signed_int8_chw: bytes
    valid_mask_hw: bytes
    sampled_rgb_hwc: bytes
    canvas_rgb_hwc: bytes
    _values_hwc: bytes
    _receipt_json: bytes

    @property
    def tensor_chw(self):
        return np.frombuffer(self.signed_int8_chw, dtype=np.int8).reshape(self.shape_chw)

    @property
    def valid_hw(self):
        return np.frombuffer(self.valid_mask_hw, dtype=np.uint8).reshape(self.shape_chw[1:])

    @property
    def values_hwc(self):
        channels, height, width = self.shape_chw
        return np.frombuffer(self._values_hwc, dtype=np.uint8).reshape(height, width, channels)

    @property
    def receipt(self):
        """A fresh JSON tree: callers cannot mutate the internal evidence."""
        return json.loads(self._receipt_json)

    @property
    def receipt_sha256(self):
        return hashlib.sha256(self._receipt_json).hexdigest()


def admit_rgb8(payload: bytes, width: int, height: int) -> RGB8Frame:
    """Admit exact immutable HWC RGB8; no coercion, resize or channel repair."""
    if type(payload) is not bytes or type(width) is not int or type(height) is not int:
        raise PreprocessError("RGB8_TYPE")
    if not (1 <= width <= 8192 and 1 <= height <= 8192):
        raise PreprocessError("RGB8_SIZE")
    if len(payload) != 3 * width * height:
        raise PreprocessError("RGB8_LENGTH")
    return RGB8Frame(payload, width, height)


def crop_roi(frame: RGB8Frame, bbox: tuple[int, int, int, int]) -> RGB8Frame:
    """Half-open native xyxy, identical bounds to scnn_dataset._bbox."""
    if type(frame) is not RGB8Frame:
        raise PreprocessError("RGB8_FRAME_TYPE")
    frame = admit_rgb8(frame.payload, frame.width, frame.height)
    if type(bbox) is not tuple or len(bbox) != 4 or any(type(v) is not int for v in bbox):
        raise PreprocessError("ROI_TYPE")
    x1, y1, x2, y2 = bbox
    if not (0 <= x1 < x2 <= frame.width and 0 <= y1 < y2 <= frame.height):
        raise PreprocessError("ROI_BOUNDS")
    source = np.frombuffer(frame.payload, dtype=np.uint8).reshape(frame.height, frame.width, 3)
    return RGB8Frame(source[y1:y2, x1:x2].tobytes(), x2 - x1, y2 - y1)


def _bindings(graph_id, allowed):
    if type(graph_id) is not str or graph_id not in allowed:
        raise PreprocessError("PREPROCESS_GRAPH_ID")
    for relative, expected in ORACLE_PINS.items():
        if hashlib.sha256((ROOT / relative).read_bytes()).hexdigest() != expected:
            raise PreprocessError("PREPROCESS_ORACLE_IDENTITY")
    from .dev_graphs import load_dev_graph_tables, graph_sha256
    from .numeric_package import load_numeric_packages, package_sha256
    graph = load_dev_graph_tables()[graph_id]
    package = load_numeric_packages()[graph_id]
    declared = package["preprocessing"]
    if (declared["integer_code"] != "U8_minus_128" or declared["layout"] != "CHW"
            or declared["zero_point"] != 0
            or declared["target_chw"] != graph["input"]["shape_chw"]):
        raise PreprocessError("PREPROCESS_NUMERIC_SCHEMA")
    return graph, package, graph_sha256(graph), package_sha256(package)


def _fit(width, height, target_w, target_h, *, clamp_minimum):
    # All products are nonnegative integers; one positive half-up size rounding.
    if target_w * height <= target_h * width:
        resized_w = target_w
        resized_h = (2 * height * target_w + width) // (2 * width)
    else:
        resized_h = target_h
        resized_w = (2 * width * target_h + height) // (2 * height)
    degenerate = resized_h == 0 or resized_w == 0
    if degenerate and not clamp_minimum:
        raise PreprocessError("COARSE_DEGENERATE")
    resized_h, resized_w = max(1, resized_h), max(1, resized_w)
    top, left = (target_h - resized_h) // 2, (target_w - resized_w) // 2
    return resized_w, resized_h, top, left, degenerate


def _finish(source, crop, bbox, binding, sampled, geometry, *, grayscale, route):
    graph, package, graph_digest, package_digest = binding
    channels, height, width = graph["input"]["shape_chw"]
    expected_channels = 1 if grayscale else 3
    if channels != expected_channels:
        raise PreprocessError("PREPROCESS_CHANNEL_SCHEMA")
    resized_w, resized_h = geometry["resized_wh"]
    top, bottom, left, right = geometry["padding_tblr"]
    if sampled.shape != (resized_h, resized_w, 3) or sampled.dtype != np.uint8:
        raise PreprocessError("PREPROCESS_SAMPLE_SCHEMA")
    canvas = np.full((height, width, 3), 128, dtype=np.uint8)
    canvas[top:height - bottom, left:width - right] = sampled
    valid = np.zeros((height, width), dtype=np.uint8)
    valid[top:height - bottom, left:width - right] = 1
    if grayscale:
        wide = canvas.astype(np.int64)
        values = ((77 * wide[:, :, 0] + 150 * wide[:, :, 1]
                   + 29 * wide[:, :, 2] + 128) // 256).astype(np.uint8)[:, :, None]
    else:
        values = canvas
    # Integer range is exactly [-128,127]; no clipping and no learned scale.
    tensor = (values.astype(np.int16) - 128).astype(np.int8).transpose(2, 0, 1)
    payload = tensor.tobytes()
    receipt = {
        "schema": "EITS_PACKAGE3_EXECUTED_PREPROCESS_1", "version": 1,
        "canonicalization": CANONICALIZATION,
        "status": STATUS, "scope": "DEV_DEMO_SYNTHETIC_ONLY",
        "predecessor_differences": {
            "predecessor": "Package1 preprocessing declarations and frozen P0",
            "declaration_superseded_for_this_execution_only": "DECLARED_NOT_EXECUTED",
            "accepted_artifacts_modified": False,
            "execution_added": "Independent HOST integer RGB8/ROI transforms with supplied synthetic pixels",
            "P0_normalization_change": "P0 float (U8-128)/128 becomes Package1-declared integer code U8-128",
            "pixel_scope": "HWC RGB8 only; RGB565 and pixel x2 excluded by Owner Round2",
            "numeric_admission": "Input real_unit_scale remains VALUE_UNSET; no calibration or quality claim",
        },
        "oracle_sources": [{"path": path, "sha256": digest} for path, digest in sorted(ORACLE_PINS.items())],
        "graph_id": graph["id"], "graph_sha256": graph_digest,
        "numeric_package_id": package["id"], "numeric_package_version": package["version"],
        "numeric_package_sha256": package_digest,
        "route": route, "source_wh": [source.width, source.height],
        "source_rgb_sha256": hashlib.sha256(source.payload).hexdigest(),
        "roi_xyxy": None if bbox is None else list(bbox),
        "crop_wh": [crop.width, crop.height],
        "crop_rgb_sha256": hashlib.sha256(crop.payload).hexdigest(),
        "geometry": geometry, "shape_chw": [channels, height, width],
        "input_layout": "HWC_RGB8", "output_layout": "CHW", "output_dtype": "S8",
        "integer_code": "U8_minus_128", "real_unit_scale": "VALUE_UNSET",
        "sampled_rgb_sha256": hashlib.sha256(sampled.tobytes()).hexdigest(),
        "canvas_rgb_sha256": hashlib.sha256(canvas.tobytes()).hexdigest(),
        "values_hwc_sha256": hashlib.sha256(values.tobytes()).hexdigest(),
        "tensor_sha256": hashlib.sha256(payload).hexdigest(),
        "valid_mask_sha256": hashlib.sha256(valid.tobytes()).hexdigest(),
        "training_authorized": False, "quality_qualified": False,
        "hardware_execution": "PARKED", "product_gates_passed": 0,
    }
    encoded = json.dumps(receipt, sort_keys=True, separators=(",", ":"),
                         ensure_ascii=True, allow_nan=False).encode("utf-8")
    return ExecutedPreprocess((channels, height, width), payload, valid.tobytes(),
                              sampled.tobytes(), canvas.tobytes(), values.tobytes(), encoded)


def preprocess_coarse(payload: bytes, width: int, height: int, *,
                      graph_id: str = "perception_coarse_dev_v1") -> ExecutedPreprocess:
    """Exact integer bilinear RGB8 coarse path; shape fixed by released graph."""
    source = admit_rgb8(payload, width, height)
    binding = _bindings(graph_id, {"perception_coarse_dev_v1", "perception_shared_helmet_ablation_dev_v1"})
    _, target_h, target_w = binding[0]["input"]["shape_chw"]
    rw, rh, top, left, degenerate = _fit(width, height, target_w, target_h, clamp_minimum=False)
    pixels = np.frombuffer(payload, np.uint8).reshape(height, width, 3)
    # Coordinates are exact signed rational integers, clamped before floor.
    xn = np.clip((2 * np.arange(rw, dtype=np.int64) + 1) * width - rw, 0, (width - 1) * 2 * rw)
    yn = np.clip((2 * np.arange(rh, dtype=np.int64) + 1) * height - rh, 0, (height - 1) * 2 * rh)
    x0, ax = np.divmod(xn, 2 * rw)
    y0, ay = np.divmod(yn, 2 * rh)
    x1, y1 = np.minimum(x0 + 1, width - 1), np.minimum(y0 + 1, height - 1)
    wx0, wy0 = 2 * rw - ax, 2 * rh - ay
    # Integer64 bounds: denominator<=983040 and numerator<=250675200.
    numerator = (
        pixels[y0[:, None], x0[None, :]].astype(np.int64) * (wy0[:, None] * wx0[None, :])[:, :, None]
        + pixels[y0[:, None], x1[None, :]].astype(np.int64) * (wy0[:, None] * ax[None, :])[:, :, None]
        + pixels[y1[:, None], x0[None, :]].astype(np.int64) * (ay[:, None] * wx0[None, :])[:, :, None]
        + pixels[y1[:, None], x1[None, :]].astype(np.int64) * (ay[:, None] * ax[None, :])[:, :, None]
    )
    denominator = 4 * rw * rh
    quotient, remainder = np.divmod(numerator, denominator)
    increment = ((2 * remainder > denominator)
                 | ((2 * remainder == denominator) & (quotient % 2 == 1)))
    sampled = (quotient + increment).astype(np.uint8)
    geometry = {
        "resized_wh": [rw, rh], "padding_tblr": [top, target_h - rh - top, left, target_w - rw - left],
        "scale_x_rational": [rw, width], "scale_y_rational": [rh, height],
        "sampling": "bilinear_half_pixel_single_final_rational_RNE",
        "degenerate_rounded_dimension_clamped": degenerate,
    }
    return _finish(source, source, None, binding, sampled, geometry,
                   grayscale=False, route="COARSE_RGB8_BILINEAR_RNE")


def preprocess_roi(payload: bytes, width: int, height: int, *, graph_id: str,
                   bbox: tuple[int, int, int, int]) -> ExecutedPreprocess:
    """P0 geometry/color with Package1 integer codes and explicit native ROI."""
    source = admit_rgb8(payload, width, height)
    crop = crop_roi(source, bbox)
    binding = _bindings(graph_id, {"helmet_roi96_dev_v1", "ocr_line32x160_dev_v1"})
    _, target_h, target_w = binding[0]["input"]["shape_chw"]
    rw, rh, top, left, degenerate = _fit(crop.width, crop.height, target_w, target_h, clamp_minimum=True)
    pixels = np.frombuffer(crop.payload, np.uint8).reshape(crop.height, crop.width, 3)
    xs = np.minimum(crop.width - 1, ((2 * np.arange(rw, dtype=np.int64) + 1) * crop.width) // (2 * rw))
    ys = np.minimum(crop.height - 1, ((2 * np.arange(rh, dtype=np.int64) + 1) * crop.height) // (2 * rh))
    sampled = pixels[ys[:, None], xs[None, :], :]
    geometry = {
        "resized_wh": [rw, rh], "padding_tblr": [top, target_h - rh - top, left, target_w - rw - left],
        "scale_x_rational": [rw, crop.width], "scale_y_rational": [rh, crop.height],
        "sampling": "nearest_integer_pixel_center_floor_tie_higher",
        "degenerate_rounded_dimension_clamped": degenerate,
    }
    return _finish(source, crop, bbox, binding, sampled, geometry,
                   grayscale=graph_id == "ocr_line32x160_dev_v1", route="ROI_P0_INTEGER_CODE")
