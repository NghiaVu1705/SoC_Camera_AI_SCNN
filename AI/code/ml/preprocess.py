"""P0 development preprocessing, frozen separately from future native/QAT.

RGB/L uint8 only; never EXIF-auto-rotate or color-profile-transform. L is
explicitly replicated into RGB. Nearest sampling uses exact integer pixel
centers. This is a crop-development contract, not production camera ingress.
"""

from __future__ import annotations

from dataclasses import dataclass
import hashlib
import io
import json
from pathlib import Path
from typing import Any

import numpy as np
from PIL import Image
import torch
from torch import Tensor

P0_SPEC = {
    "decode": "RGB_or_L_replicate_no_EXIF_no_colorprofile",
    "resize": "integer_half_up_aspect_fit",
    "sample": "nearest_pixel_center_floor_tie_higher",
    "padding": "center_u8_128_odd_bottom_right",
    "normalize": "FP32_(u8-128)/128",
    "ocr_gray": "(77R+150G+29B+128)>>8",
    "helmet_hw": [96, 96],
    "ocr_hw": [32, 160],
}


def canonical_sha256(value: Any) -> str:
    encoded = json.dumps(value, sort_keys=True, separators=(",", ":"),
                         ensure_ascii=False, allow_nan=False).encode("utf-8")
    return hashlib.sha256(encoded).hexdigest()


def read_preprocess_contract(path: Path, expected_sha256: str) -> dict[str, Any]:
    raw = path.read_bytes()
    if hashlib.sha256(raw).hexdigest() != expected_sha256:
        raise ValueError("Preprocessing config bytes differ from root approval")
    config = json.loads(raw)
    if (config.get("schema") != "EITS_NEXT_PREPROCESS_1" or
            config.get("status") != "DEVELOPMENT_CANDIDATE" or
            config.get("revision") != "P0" or config.get("spec") != P0_SPEC):
        raise ValueError("Unsupported/incomplete preprocessing contract; root review required")
    return config


@dataclass(frozen=True)
class PreprocessedCrop:
    tensor_chw: Tensor
    valid_hw: Tensor
    geometry: dict[str, Any]


def _half_up_ratio(numerator: int, denominator: int) -> int:
    return (2 * numerator + denominator) // (2 * denominator)


def preprocess_crop(image_bytes: bytes, graph_id: str, *, expected_wh: tuple[int, int]) -> PreprocessedCrop:
    if graph_id not in {"helmet_roi96", "ocr_line32x160"}:
        raise ValueError("P0 pilot preprocessing supports helmet/OCR crops only")
    with Image.open(io.BytesIO(image_bytes)) as image:
        if image.mode not in {"RGB", "L"}:
            raise ValueError(f"P0 rejects undocumented RGB conversion from {image.mode}")
        if image.size != expected_wh or image.width < 1 or image.height < 1:
            raise ValueError("Decoded geometry differs from immutable source metadata")
        if image.width * image.height > 64 * 1024 * 1024:
            raise ValueError("Crop decode exceeds the development loader pixel bound")
        mode = image.mode
        image.load()
        pixels = np.asarray(image, dtype=np.uint8)
        if mode == "L":
            pixels = np.repeat(pixels[:, :, None], 3, axis=2)
        else:
            pixels = pixels.copy()
    source_h, source_w = pixels.shape[:2]
    target_h, target_w = P0_SPEC["helmet_hw"] if graph_id == "helmet_roi96" else P0_SPEC["ocr_hw"]
    if target_w * source_h <= target_h * source_w:
        resized_w = target_w
        resized_h = _half_up_ratio(source_h * target_w, source_w)
    else:
        resized_h = target_h
        resized_w = _half_up_ratio(source_w * target_h, source_h)
    degenerate_clamp = resized_h < 1 or resized_w < 1
    resized_h, resized_w = max(1, resized_h), max(1, resized_w)
    ys = np.minimum(source_h - 1, ((2 * np.arange(resized_h, dtype=np.int64) + 1) * source_h) // (2 * resized_h))
    xs = np.minimum(source_w - 1, ((2 * np.arange(resized_w, dtype=np.int64) + 1) * source_w) // (2 * resized_w))
    resized = pixels[ys[:, None], xs[None, :], :]
    top, left = (target_h - resized_h) // 2, (target_w - resized_w) // 2
    bottom, right = target_h - resized_h - top, target_w - resized_w - left
    canvas = np.full((target_h, target_w, 3), 128, dtype=np.uint8)
    canvas[top:top + resized_h, left:left + resized_w] = resized
    valid = np.zeros((target_h, target_w), dtype=np.bool_)
    valid[top:top + resized_h, left:left + resized_w] = True
    if graph_id == "ocr_line32x160":
        # uint32 accumulation makes the specified integer operation explicit.
        rgb = canvas.astype(np.uint32)
        values = ((77 * rgb[:, :, 0] + 150 * rgb[:, :, 1] + 29 * rgb[:, :, 2] + 128) >> 8)
        values = values.astype(np.uint8)[:, :, None]
    else:
        values = canvas
    normalized = (values.astype(np.float32) - np.float32(128)) / np.float32(128)
    chw = np.ascontiguousarray(normalized.transpose(2, 0, 1))
    return PreprocessedCrop(torch.from_numpy(chw), torch.from_numpy(valid), {
        "contract": "P0_DEVELOPMENT_CANDIDATE", "decoded_mode": mode,
        "source_wh": [source_w, source_h], "resized_hw": [resized_h, resized_w],
        "target_hw": [target_h, target_w], "padding_tblr": [top, bottom, left, right],
        "degenerate_rounded_dimension_clamped": degenerate_clamp,
        "scale_x_rational": [resized_w, source_w], "scale_y_rational": [resized_h, source_h],
        "source_crop_geometry_only": True, "new_box_parent_row_or_text_labels": False,
    })
