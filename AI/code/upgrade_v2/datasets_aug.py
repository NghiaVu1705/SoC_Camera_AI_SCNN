"""Upgraded datasets for all 4 EITS SCNN models (exact FPGA P0 pixel math + KD + strong augmentation).

Every dataset reads ONLY from the specified split (typically ``internal_train``) and NEVER touches ``public_test``.
"""
from __future__ import annotations

import json
import math
import random
from pathlib import Path
from typing import Any, Mapping, Sequence

import numpy as np
from PIL import Image, ImageEnhance, ImageFilter
import torch
from torch.utils.data import Dataset

from software.ml.losses import OCR_ALPHABET
from software.ml.scnn_dataset import _fit
from software.public_data.coarse_box_b import encode_size
from software.public_data.encoders import (
    COARSE_GRIDS,
    HELMET_CLASSES,
    KNOWN_NON_MOTORCYCLE,
    MIN_BOX_PX,
    rectify_quad,
    semantic_quad,
)
from software.public_data.render import letterbox_geometry
from .losses import draw_gaussian_2d


def _load_records(built_dir: Path, task: str, split: str) -> tuple[Path, list[dict[str, Any]]]:
    """Read records for one task and split from a built directory without upfront image hashing."""
    built_dir = Path(built_dir)
    cfg = json.loads((built_dir / "config.json").read_text(encoding="utf-8"))
    root = Path(cfg["root"])
    rows: list[dict[str, Any]] = []
    with (built_dir / cfg["records"]["path"]).open("r", encoding="utf-8") as f:
        for line in f:
            if not line.strip():
                continue
            r = json.loads(line)
            if r["graph_id"] == task and r["split"] == split:
                rows.append(r)
    return root, rows


load_public_records = _load_records


def _open_rgb(path: Path) -> np.ndarray:
    with Image.open(path) as im:
        if im.mode != "RGB":
            im = im.convert("RGB")
        return np.asarray(im, dtype=np.uint8)


def _photometric_u8(arr: np.ndarray, rng: random.Random) -> np.ndarray:
    """Fast photometric jitter (brightness, contrast, gamma, color, slight blur/noise) on HWC uint8."""
    im = Image.fromarray(arr)
    if rng.random() < 0.7:
        im = ImageEnhance.Brightness(im).enhance(rng.uniform(0.75, 1.25))
    if rng.random() < 0.7:
        im = ImageEnhance.Contrast(im).enhance(rng.uniform(0.75, 1.25))
    if rng.random() < 0.6:
        im = ImageEnhance.Color(im).enhance(rng.uniform(0.75, 1.25))
    if rng.random() < 0.15:
        im = im.filter(ImageFilter.GaussianBlur(radius=rng.uniform(0.3, 1.0)))
    out = np.asarray(im, dtype=np.float32)
    if rng.random() < 0.5:
        gamma = math.exp(rng.uniform(math.log(0.8), math.log(1.25)))
        out = 255.0 * np.power(np.clip(out / 255.0, 0.0, 1.0), gamma)
    if rng.random() < 0.5:
        sigma = rng.uniform(0.5, 4.0)
        out = out + np.random.default_rng(rng.randrange(1 << 30)).normal(0.0, sigma, out.shape).astype(np.float32)
    return np.clip(np.rint(out), 0.0, 255.0).astype(np.uint8)


def _u8_hwc_to_s8_chw_float(arr: np.ndarray) -> torch.Tensor:
    """Exact FPGA input normalization: (U8 - 128) / 128.0 in CHW float32."""
    chw = np.ascontiguousarray(((arr.astype(np.float32) - 128.0) / 128.0).transpose(2, 0, 1))
    return torch.from_numpy(chw)


def _half_up_ratio(numerator: int, denominator: int) -> int:
    return (2 * numerator + denominator) // (2 * denominator)


def _p0_nearest_fit_rgb(crop_rgb: np.ndarray, target_hw: tuple[int, int]) -> tuple[np.ndarray, tuple[int, int, int, int]]:
    """Bit-exact P0 nearest pixel-center aspect-fit into target_hw with 128 pad (software/ml/preprocess.py)."""
    source_h, source_w = crop_rgb.shape[:2]
    target_h, target_w = target_hw
    if target_w * source_h <= target_h * source_w:
        resized_w = target_w
        resized_h = _half_up_ratio(source_h * target_w, source_w)
    else:
        resized_h = target_h
        resized_w = _half_up_ratio(source_w * target_h, source_h)
    resized_h, resized_w = max(1, resized_h), max(1, resized_w)
    ys = np.minimum(source_h - 1, ((2 * np.arange(resized_h, dtype=np.int64) + 1) * source_h) // (2 * resized_h))
    xs = np.minimum(source_w - 1, ((2 * np.arange(resized_w, dtype=np.int64) + 1) * source_w) // (2 * resized_w))
    resized = crop_rgb[ys[:, None], xs[None, :], :]
    top, left = (target_h - resized_h) // 2, (target_w - resized_w) // 2
    canvas = np.full((target_h, target_w, 3), 128, dtype=np.uint8)
    canvas[top:top + resized_h, left:left + resized_w] = resized
    return canvas, (resized_w, resized_h, left, top)


def fpga_ocr_preprocess_rgb(crop_rgb: np.ndarray) -> torch.Tensor:
    """Bit-exact FPGA P0 OCR preprocess: nearest-fit 32x160 RGB pad 128, then (77R+150G+29B+128)>>8, S8/128."""
    canvas, _ = _p0_nearest_fit_rgb(crop_rgb, (32, 160))
    rgb = canvas.astype(np.uint32)
    gray = ((77 * rgb[:, :, 0] + 150 * rgb[:, :, 1] + 29 * rgb[:, :, 2] + 128) >> 8).astype(np.uint8)
    arr = ((gray.astype(np.float32) - np.float32(128)) / np.float32(128))[None, :, :]
    return torch.from_numpy(np.ascontiguousarray(arr))


# ------------------------------------------------------------------------------------------------
# 1. COARSE DATASET (Gaussian CenterNet heatmaps + Mosaic + Random Scale/Translate + HFlip + YOLO KD)
# ------------------------------------------------------------------------------------------------
def _place_on_canvas(
    pixels: np.ndarray,
    entities: Sequence[Mapping[str, Any]],
    ignore_regions: Sequence[Sequence[float]],
    teacher_boxes: Sequence[Mapping[str, Any]] = (),
    *,
    scale_jitter: float = 1.0,
    dx_shift: int = 0,
    dy_shift: int = 0,
    hflip: bool = False,
) -> tuple[np.ndarray, np.ndarray, list[dict[str, Any]], list[list[float]], list[dict[str, Any]]]:
    """Render an image onto 384x640 canvas with scale jitter, translation, and hflip, transforming GT & teacher boxes."""
    h, w = pixels.shape[:2]
    rw, rh, _, _ = letterbox_geometry(w, h)
    new_w = max(16, int(round(rw * scale_jitter)))
    new_h = max(16, int(round(rh * scale_jitter)))
    pil = Image.fromarray(pixels)
    if hflip:
        pil = pil.transpose(Image.FLIP_LEFT_RIGHT)
    resized = np.asarray(pil.resize((new_w, new_h), Image.BILINEAR), dtype=np.uint8)

    paste_x = int(round((640 - new_w) / 2.0)) + dx_shift
    paste_y = int(round((384 - new_h) / 2.0)) + dy_shift

    canvas = np.full((384, 640, 3), 128, dtype=np.uint8)
    valid_px = np.zeros((384, 640), dtype=bool)

    src_x0, src_y0 = max(0, -paste_x), max(0, -paste_y)
    dst_x0, dst_y0 = max(0, paste_x), max(0, paste_y)
    copy_w = min(new_w - src_x0, 640 - dst_x0)
    copy_h = min(new_h - src_y0, 384 - dst_y0)

    if copy_w > 0 and copy_h > 0:
        canvas[dst_y0:dst_y0 + copy_h, dst_x0:dst_x0 + copy_w] = resized[src_y0:src_y0 + copy_h, src_x0:src_x0 + copy_w]
        valid_px[dst_y0:dst_y0 + copy_h, dst_x0:dst_x0 + copy_w] = True

    sx, sy = new_w / w, new_h / h

    def map_box(b: Sequence[float]) -> tuple[list[float], float]:
        bx1, by1, bx2, by2 = float(b[0]), float(b[1]), float(b[2]), float(b[3])
        if hflip:
            bx1, bx2 = w - bx2, w - bx1
        x1 = paste_x + bx1 * sx
        y1 = paste_y + by1 * sy
        x2 = paste_x + bx2 * sx
        y2 = paste_y + by2 * sy
        orig_area = max(1e-6, (x2 - x1) * (y2 - y1))
        cx1, cy1 = max(0.0, min(640.0, x1)), max(0.0, min(384.0, y1))
        cx2, cy2 = max(0.0, min(640.0, x2)), max(0.0, min(384.0, y2))
        kept_area = max(0.0, cx2 - cx1) * max(0.0, cy2 - cy1)
        return [cx1, cy1, cx2, cy2], kept_area / orig_area

    out_entities: list[dict[str, Any]] = []
    for e in entities:
        mb, frac = map_box(e["bbox"])
        if mb[2] - mb[0] >= MIN_BOX_PX and mb[3] - mb[1] >= MIN_BOX_PX and frac >= 0.25:
            ne = dict(e)
            ne["bbox"] = mb
            out_entities.append(ne)

    out_ignores: list[list[float]] = []
    for r in ignore_regions:
        mb, frac = map_box(r)
        if mb[2] - mb[0] >= 2.0 and mb[3] - mb[1] >= 2.0 and frac >= 0.2:
            out_ignores.append(mb)

    out_teacher: list[dict[str, Any]] = []
    for tb in teacher_boxes:
        mb, frac = map_box(tb["bbox"])
        if mb[2] - mb[0] >= MIN_BOX_PX and mb[3] - mb[1] >= MIN_BOX_PX and frac >= 0.25:
            out_teacher.append({"bbox": mb, "score": float(tb["score"]), "subtype": tb.get("subtype", "unknown")})

    return canvas, valid_px, out_entities, out_ignores, out_teacher


def encode_coarse_gaussian_canvas(
    entities: Sequence[Mapping[str, Any]],
    ignore_regions: Sequence[Sequence[float]],
    valid_px_by_cat: Mapping[str, np.ndarray],
    exhaustive_mask_by_cat: Mapping[str, np.ndarray],
    *,
    teacher_boxes: Sequence[Mapping[str, Any]] = (),
    teacher_valid_grid: np.ndarray | None = None,
    neighbor_box_weight: float = 0.25,
) -> dict[str, torch.Tensor]:
    """Encode canvas-space entities + optional teacher predictions into Gaussian heatmaps & log-size targets."""
    veh_hm = np.zeros((48, 80), dtype=np.float32)
    rid_hm = np.zeros((96, 160), dtype=np.float32)
    head_hm = np.zeros((96, 160), dtype=np.float32)

    veh_box = np.zeros((4, 48, 80), dtype=np.float32)
    rid_box = np.zeros((4, 96, 160), dtype=np.float32)
    head_box = np.zeros((4, 96, 160), dtype=np.float32)

    veh_bw = np.zeros((48, 80), dtype=np.float32)
    rid_bw = np.zeros((96, 160), dtype=np.float32)
    head_bw = np.zeros((96, 160), dtype=np.float32)

    moto_tgt = np.zeros((48, 80), dtype=np.float32)
    moto_val = np.zeros((48, 80), dtype=bool)

    hm_map = {"vehicle": veh_hm, "rider": rid_hm, "head": head_hm}
    box_map = {"vehicle": veh_box, "rider": rid_box, "head": head_box}
    bw_map = {"vehicle": veh_bw, "rider": rid_bw, "head": head_bw}
    ignore_cell = {cat: np.zeros((gh, gw), dtype=bool) for cat, (_, _, gh, gw) in COARSE_GRIDS.items()}
    used_center: dict[str, set[tuple[int, int]]] = {cat: set() for cat in COARSE_GRIDS}

    def mark_ignore(cat: str, box: Sequence[float]) -> None:
        _, stride, gh, gw = COARSE_GRIDS[cat]
        c0 = max(0, int(math.floor(box[0] / stride)))
        c1 = min(gw - 1, int(math.floor(box[2] / stride)))
        r0 = max(0, int(math.floor(box[1] / stride)))
        r1 = min(gh - 1, int(math.floor(box[3] / stride)))
        if c0 <= c1 and r0 <= r1:
            ignore_cell[cat][r0:r1 + 1, c0:c1 + 1] = True

    for reg in ignore_regions:
        for cat in COARSE_GRIDS:
            mark_ignore(cat, reg)

    placed: list[tuple[str, Mapping[str, Any], Sequence[float]]] = []
    for ent in sorted(entities, key=lambda e: -max(0.0, e["bbox"][2] - e["bbox"][0]) * max(0.0, e["bbox"][3] - e["bbox"][1])):
        cat = ent["category"]
        if cat not in COARSE_GRIDS:
            continue
        x1, y1, x2, y2 = ent["bbox"]
        bw, bh = x2 - x1, y2 - y1
        if ent.get("ignore") or bw < MIN_BOX_PX or bh < MIN_BOX_PX:
            mark_ignore(cat, ent["bbox"])
            continue
        _, stride, gh, gw = COARSE_GRIDS[cat]
        cx, cy = (x1 + x2) * 0.5, (y1 + y2) * 0.5
        col, row = int(cx // stride), int(cy // stride)
        if not (0 <= col < gw and 0 <= row < gh):
            continue

        sig_x = max(0.55, min(6.0, bw / (6.0 * stride)))
        sig_y = max(0.55, min(6.0, bh / (6.0 * stride)))
        rx, ry = max(1, int(math.ceil(3.0 * sig_x))), max(1, int(math.ceil(3.0 * sig_y)))
        draw_gaussian_2d(hm_map[cat], cx / stride, cy / stride, sig_x, sig_y, rx, ry)

        used_center[cat].add((row, col))
        lw, lh = encode_size(bw, stride, "log"), encode_size(bh, stride, "log")
        box_map[cat][0, row, col] = lw
        box_map[cat][1, row, col] = lh
        box_map[cat][2, row, col] = cx / stride - col
        box_map[cat][3, row, col] = cy / stride - row
        bw_map[cat][row, col] = 1.0

        if cat == "vehicle":
            sub = ent.get("subtype", "unknown")
            if sub == "motorcycle":
                moto_tgt[row, col], moto_val[row, col] = 1.0, True
            elif sub in KNOWN_NON_MOTORCYCLE:
                moto_tgt[row, col], moto_val[row, col] = 0.0, True

        placed.append((cat, ent, ent["bbox"]))

    if neighbor_box_weight > 0:
        for cat, _, box in placed:
            _, stride, gh, gw = COARSE_GRIDS[cat]
            x1, y1, x2, y2 = box
            bw, bh = x2 - x1, y2 - y1
            cx, cy = (x1 + x2) * 0.5, (y1 + y2) * 0.5
            col, row = int(cx // stride), int(cy // stride)
            lw, lh = encode_size(bw, stride, "log"), encode_size(bh, stride, "log")
            for dr, dc in ((-1, 0), (1, 0), (0, -1), (0, 1)):
                nr, nc = row + dr, col + dc
                if not (0 <= nr < gh and 0 <= nc < gw) or (nr, nc) in used_center[cat]:
                    continue
                cell_cx, cell_cy = (nc + 0.5) * stride, (nr + 0.5) * stride
                if abs(cell_cx - cx) <= 0.175 * bw and abs(cell_cy - cy) <= 0.175 * bh:
                    box_map[cat][0, nr, nc] = lw
                    box_map[cat][1, nr, nc] = lh
                    box_map[cat][2, nr, nc] = cx / stride - nc
                    box_map[cat][3, nr, nc] = cy / stride - nr
                    bw_map[cat][nr, nc] = neighbor_box_weight

    hm_valid_map: dict[str, np.ndarray] = {}
    for cat in COARSE_GRIDS:
        v = (exhaustive_mask_by_cat[cat] & valid_px_by_cat[cat] & ~ignore_cell[cat]) | (hm_map[cat] >= 0.999)
        hm_valid_map[cat] = v

    # Teacher vehicle KD grids (soft confidence-weighted Gaussian + high-conf teacher boxes)
    t_veh_hm = np.zeros((48, 80), dtype=np.float32)
    t_veh_box = np.zeros((4, 48, 80), dtype=np.float32)
    t_veh_bw = np.zeros((48, 80), dtype=np.float32)
    if teacher_valid_grid is None:
        t_veh_hm_valid = np.zeros((48, 80), dtype=bool)
    else:
        t_veh_hm_valid = teacher_valid_grid & valid_px_by_cat["vehicle"] & ~ignore_cell["vehicle"]

    if teacher_boxes and bool(t_veh_hm_valid.any()):
        _, stride, gh, gw = COARSE_GRIDS["vehicle"]
        for tb in sorted(teacher_boxes, key=lambda b: float(b["score"])):
            x1, y1, x2, y2 = tb["bbox"]
            bw, bh = x2 - x1, y2 - y1
            if bw < MIN_BOX_PX or bh < MIN_BOX_PX:
                continue
            cx, cy = (x1 + x2) * 0.5, (y1 + y2) * 0.5
            col, row = int(cx // stride), int(cy // stride)
            if not (0 <= col < gw and 0 <= row < gh):
                continue
            score = float(np.clip(tb["score"], 0.0, 1.0))
            sig_x = max(0.55, min(6.0, bw / (6.0 * stride)))
            sig_y = max(0.55, min(6.0, bh / (6.0 * stride)))
            rx, ry = max(1, int(math.ceil(3.0 * sig_x))), max(1, int(math.ceil(3.0 * sig_y)))
            tmp = np.zeros((gh, gw), dtype=np.float32)
            draw_gaussian_2d(tmp, cx / stride, cy / stride, sig_x, sig_y, rx, ry)
            np.maximum(t_veh_hm, tmp * score, out=t_veh_hm)
            if score >= 0.45:
                t_veh_box[0, row, col] = encode_size(bw, stride, "log")
                t_veh_box[1, row, col] = encode_size(bh, stride, "log")
                t_veh_box[2, row, col] = cx / stride - col
                t_veh_box[3, row, col] = cy / stride - row
                t_veh_bw[row, col] = score

    return {
        "veh_hm": torch.from_numpy(veh_hm),
        "veh_hm_valid": torch.from_numpy(hm_valid_map["vehicle"]),
        "veh_box": torch.from_numpy(veh_box),
        "veh_box_weight": torch.from_numpy(veh_bw),
        "moto_target": torch.from_numpy(moto_tgt),
        "moto_valid": torch.from_numpy(moto_val),
        "rid_hm": torch.from_numpy(rid_hm),
        "rid_hm_valid": torch.from_numpy(hm_valid_map["rider"]),
        "rid_box": torch.from_numpy(rid_box),
        "rid_box_weight": torch.from_numpy(rid_bw),
        "head_hm": torch.from_numpy(head_hm),
        "head_hm_valid": torch.from_numpy(hm_valid_map["head"]),
        "head_box": torch.from_numpy(head_box),
        "head_box_weight": torch.from_numpy(head_bw),
        "t_veh_hm": torch.from_numpy(t_veh_hm),
        "t_veh_hm_valid": torch.from_numpy(t_veh_hm_valid),
        "t_veh_box": torch.from_numpy(t_veh_box),
        "t_veh_box_weight": torch.from_numpy(t_veh_bw),
    }


def _build_cell_masks(
    valid_px: np.ndarray,
    entities: Sequence[Mapping[str, Any]],
    coverage: Mapping[str, str],
) -> tuple[dict[str, np.ndarray], dict[str, np.ndarray]]:
    valid_grid: dict[str, np.ndarray] = {}
    exh_grid: dict[str, np.ndarray] = {}
    for cat, (_, stride, gh, gw) in COARSE_GRIDS.items():
        ys = np.arange(gh) * stride + stride // 2
        xs = np.arange(gw) * stride + stride // 2
        valid_grid[cat] = valid_px[ys[:, None], xs[None, :]]
        pol = coverage.get(cat, "none")
        if pol == "exhaustive":
            exh_grid[cat] = np.ones((gh, gw), dtype=bool)
        elif pol == "outside_vehicle_context":
            mask = np.ones((gh, gw), dtype=bool)
            for e in entities:
                if e["category"] != "vehicle":
                    continue
                x1, y1, x2, y2 = e["bbox"]
                w, h = x2 - x1, y2 - y1
                c0 = max(0, int(math.floor((x1 - 0.25 * w) / stride)))
                c1 = min(gw - 1, int(math.floor((x2 + 0.25 * w) / stride)))
                r0 = max(0, int(math.floor((y1 - 1.0 * h) / stride)))
                r1 = min(gh - 1, int(math.floor((y2 + 0.1 * h) / stride)))
                if c0 <= c1 and r0 <= r1:
                    mask[r0:r1 + 1, c0:c1 + 1] = False
            exh_grid[cat] = mask
        else:
            exh_grid[cat] = np.zeros((gh, gw), dtype=bool)
    return valid_grid, exh_grid


class CoarseUpgradedDataset(Dataset):
    """Upgraded coarse dataset with Mosaic + Scale/Translate + HFlip + Gaussian heatmaps + optional YOLO KD."""

    def __init__(
        self,
        built_dir: Path,
        split: str = "internal_train",
        *,
        augment: bool = True,
        mosaic_prob: float = 0.45,
        hflip_prob: float = 0.5,
        scale_range: tuple[float, float] = (0.6, 1.4),
        dhaka_repeat: int = 2,
        teacher_preds_path: Path | None = None,
        seed: int = 2026,
    ) -> None:
        self.root, raw_rows = _load_records(built_dir, "perception_coarse", split)
        self.augment = augment and (split == "internal_train")
        self.mosaic_prob = mosaic_prob if self.augment else 0.0
        self.hflip_prob = hflip_prob if self.augment else 0.0
        self.scale_range = scale_range
        self.seed = seed
        self.teacher_preds: dict[str, list[dict[str, Any]]] = (
            torch.load(teacher_preds_path, map_location="cpu", weights_only=False)
            if (teacher_preds_path is not None and Path(teacher_preds_path).is_file())
            else {}
        )
        if self.augment and dhaka_repeat > 1:
            rows: list[dict[str, Any]] = []
            for r in raw_rows:
                rep = dhaka_repeat if r["dataset"] in ("dhakaai", "helmet_osf") else 1
                rows.extend([r] * rep)
            self.records = rows
        else:
            self.records = raw_rows

    def __len__(self) -> int:
        return len(self.records)

    def _load_single(
        self, idx: int, rng: random.Random
    ) -> tuple[np.ndarray, np.ndarray, list[dict[str, Any]], list[list[float]], dict[str, str], list[dict[str, Any]], bool]:
        row = self.records[idx]
        pixels = _open_rgb(self.root / row["image"]["path"])
        ann = row["annotation"]
        sid = row["sample_id"]
        has_t = sid in self.teacher_preds
        t_raw = self.teacher_preds.get(sid, ())

        scale = rng.uniform(self.scale_range[0], self.scale_range[1]) if self.augment else 1.0
        dx = rng.randint(-64, 64) if self.augment else 0
        dy = rng.randint(-38, 38) if self.augment else 0
        hflip = (rng.random() < self.hflip_prob) if self.augment else False
        canvas, valid_px, ents, igs, t_boxes = _place_on_canvas(
            pixels, ann["entities"], ann.get("ignore_regions", ()), t_raw,
            scale_jitter=scale, dx_shift=dx, dy_shift=dy, hflip=hflip,
        )
        return canvas, valid_px, ents, igs, dict(ann["coverage"]), t_boxes, has_t

    def _load_mosaic(self, idx: int, rng: random.Random) -> tuple[np.ndarray, dict[str, torch.Tensor]]:
        idxs = [idx] + [rng.randrange(len(self.records)) for _ in range(3)]
        xc = rng.randint(160, 480)
        yc = rng.randint(96, 288)
        quads = [(0, 0, xc, yc), (xc, 0, 640, yc), (0, yc, xc, 384), (xc, yc, 640, 384)]

        canvas = np.full((384, 640, 3), 128, dtype=np.uint8)
        valid_grid = {cat: np.zeros((gh, gw), dtype=bool) for cat, (_, _, gh, gw) in COARSE_GRIDS.items()}
        exh_grid = {cat: np.zeros((gh, gw), dtype=bool) for cat, (_, _, gh, gw) in COARSE_GRIDS.items()}
        t_valid_grid = np.zeros((48, 80), dtype=bool)
        all_ents: list[dict[str, Any]] = []
        all_igs: list[list[float]] = []
        all_tboxes: list[dict[str, Any]] = []

        for q_idx, (qx1, qy1, qx2, qy2) in zip(idxs, quads):
            row = self.records[q_idx]
            pixels = _open_rgb(self.root / row["image"]["path"])
            ann = row["annotation"]
            sid = row["sample_id"]
            has_t = sid in self.teacher_preds
            t_raw = self.teacher_preds.get(sid, ())

            scale = rng.uniform(0.5, 1.0)
            dx = rng.randint(-48, 48)
            dy = rng.randint(-32, 32)
            hflip = rng.random() < self.hflip_prob
            sub_c, sub_v, sub_e, sub_ig, sub_tb = _place_on_canvas(
                pixels, ann["entities"], ann.get("ignore_regions", ()), t_raw,
                scale_jitter=scale, dx_shift=dx, dy_shift=dy, hflip=hflip,
            )
            canvas[qy1:qy2, qx1:qx2] = sub_c[qy1:qy2, qx1:qx2]
            q_vpx = np.zeros((384, 640), dtype=bool)
            q_vpx[qy1:qy2, qx1:qx2] = sub_v[qy1:qy2, qx1:qx2]
            vg, eg = _build_cell_masks(q_vpx, sub_e, ann["coverage"])
            for cat, (_, stride, gh, gw) in COARSE_GRIDS.items():
                ys = np.arange(gh) * stride + stride // 2
                xs = np.arange(gw) * stride + stride // 2
                in_q = ((ys >= qy1) & (ys < qy2))[:, None] & ((xs >= qx1) & (xs < qx2))[None, :]
                valid_grid[cat][in_q] = vg[cat][in_q]
                exh_grid[cat][in_q] = eg[cat][in_q]
                if cat == "vehicle" and has_t:
                    t_valid_grid[in_q] = vg["vehicle"][in_q]

            for e in sub_e:
                x1, y1, x2, y2 = e["bbox"]
                orig_a = max(1e-6, (x2 - x1) * (y2 - y1))
                cx1, cy1 = max(float(qx1), min(float(qx2), x1)), max(float(qy1), min(float(qy2), y1))
                cx2, cy2 = max(float(qx1), min(float(qx2), x2)), max(float(qy1), min(float(qy2), y2))
                kept_a = max(0.0, cx2 - cx1) * max(0.0, cy2 - cy1)
                if cx2 - cx1 >= MIN_BOX_PX and cy2 - cy1 >= MIN_BOX_PX and kept_a / orig_a >= 0.25:
                    ne = dict(e)
                    ne["bbox"] = [cx1, cy1, cx2, cy2]
                    all_ents.append(ne)
            for r in sub_ig:
                cx1, cy1 = max(float(qx1), min(float(qx2), r[0])), max(float(qy1), min(float(qy2), r[1]))
                cx2, cy2 = max(float(qx1), min(float(qx2), r[2])), max(float(qy1), min(float(qy2), r[3]))
                if cx2 - cx1 >= 2.0 and cy2 - cy1 >= 2.0:
                    all_igs.append([cx1, cy1, cx2, cy2])
            for tb in sub_tb:
                x1, y1, x2, y2 = tb["bbox"]
                orig_a = max(1e-6, (x2 - x1) * (y2 - y1))
                cx1, cy1 = max(float(qx1), min(float(qx2), x1)), max(float(qy1), min(float(qy2), y1))
                cx2, cy2 = max(float(qx1), min(float(qx2), x2)), max(float(qy1), min(float(qy2), y2))
                kept_a = max(0.0, cx2 - cx1) * max(0.0, cy2 - cy1)
                if cx2 - cx1 >= MIN_BOX_PX and cy2 - cy1 >= MIN_BOX_PX and kept_a / orig_a >= 0.25:
                    all_tboxes.append({"bbox": [cx1, cy1, cx2, cy2], "score": tb["score"], "subtype": tb["subtype"]})

        canvas = _photometric_u8(canvas, rng)
        targets = encode_coarse_gaussian_canvas(
            all_ents, all_igs, valid_grid, exh_grid,
            teacher_boxes=all_tboxes, teacher_valid_grid=t_valid_grid,
        )
        return canvas, targets

    def __getitem__(self, idx: int) -> tuple[torch.Tensor, dict[str, torch.Tensor]]:
        rng = random.Random(self.seed + idx + random.randrange(1 << 24)) if self.augment else random.Random(idx)
        if self.augment and self.mosaic_prob > 0 and rng.random() < self.mosaic_prob:
            canvas, targets = self._load_mosaic(idx, rng)
        else:
            canvas, valid_px, ents, igs, cov, t_boxes, has_t = self._load_single(idx, rng)
            if self.augment:
                canvas = _photometric_u8(canvas, rng)
            vg, eg = _build_cell_masks(valid_px, ents, cov)
            t_vgrid = np.ones((48, 80), dtype=bool) if has_t else np.zeros((48, 80), dtype=bool)
            targets = encode_coarse_gaussian_canvas(
                ents, igs, vg, eg, teacher_boxes=t_boxes, teacher_valid_grid=t_vgrid,
            )
        return _u8_hwc_to_s8_chw_float(canvas), targets


# ------------------------------------------------------------------------------------------------
# 2. PLATE DATASET (public_all_v6 = 108k plates, ROI jitter + HFlip + Gaussian heatmap + Wing targets)
# ------------------------------------------------------------------------------------------------
def flip_plate_quad_horiz(proj: Sequence[tuple[float, float]], width: float = 192.0) -> list[tuple[float, float]]:
    """Mirror clockwise (TL, TR, BR, BL) plate quad horizontally -> clockwise (TL', TR', BR', BL')."""
    tl, tr, br, bl = proj
    return [
        (width - tr[0], tr[1]),
        (width - tl[0], tl[1]),
        (width - bl[0], bl[1]),
        (width - br[0], br[1]),
    ]


class PlateUpgradedDataset(Dataset):
    """Upgraded plate corner dataset using all CCPD-Green + CCPD2019 records with ROI jitter & HFlip."""

    def __init__(
        self,
        built_dir: Path,
        split: str = "internal_train",
        *,
        augment: bool = True,
        green_repeat: int = 4,
        hflip_prob: float = 0.5,
    ) -> None:
        self.root, raw_rows = _load_records(built_dir, "plate_roi128x192", split)
        self.augment = augment and (split == "internal_train")
        self.hflip_prob = hflip_prob if self.augment else 0.0
        if self.augment and green_repeat > 1:
            rows: list[dict[str, Any]] = []
            for r in raw_rows:
                rep = green_repeat if r["dataset"] == "ccpd_green" else 1
                rows.extend([r] * rep)
            self.records = rows
        else:
            self.records = raw_rows

    def __len__(self) -> int:
        return len(self.records)

    def __getitem__(self, idx: int) -> tuple[torch.Tensor, dict[str, torch.Tensor]]:
        rng = random.Random()
        row = self.records[idx]
        pixels = _open_rgb(self.root / row["image"]["path"])
        h, w = pixels.shape[:2]
        ann = row["annotation"]
        x1, y1, x2, y2 = [int(v) for v in ann["roi"]]
        px1, py1, px2, py2 = [float(v) for v in ann["plate_bbox"]]
        corners = [list(map(float, p)) for p in semantic_quad(ann["corners"])]

        if self.augment:
            rw_old, rh_old = x2 - x1, y2 - y1
            jx1 = int(round(rng.uniform(-0.18, 0.18) * rw_old))
            jy1 = int(round(rng.uniform(-0.18, 0.18) * rh_old))
            jx2 = int(round(rng.uniform(-0.18, 0.18) * rw_old))
            jy2 = int(round(rng.uniform(-0.18, 0.18) * rh_old))
            nx1 = max(0, min(int(math.floor(px1)), x1 + jx1))
            ny1 = max(0, min(int(math.floor(py1)), y1 + jy1))
            nx2 = min(w, max(int(math.ceil(px2)), x2 + jx2))
            ny2 = min(h, max(int(math.ceil(py2)), y2 + jy2))
            if nx2 - nx1 >= 16 and ny2 - ny1 >= 12:
                x1, y1, x2, y2 = nx1, ny1, nx2, ny2

        cw, ch = x2 - x1, y2 - y1
        resized_w, resized_h, left, top = _fit(cw, ch, (192, 128))
        crop = pixels[y1:y2, x1:x2]
        xs = np.minimum(cw - 1, ((2 * np.arange(resized_w, dtype=np.int64) + 1) * cw) // (2 * resized_w))
        ys = np.minimum(ch - 1, ((2 * np.arange(resized_h, dtype=np.int64) + 1) * ch) // (2 * resized_h))
        canvas = np.full((128, 192, 3), 128, dtype=np.uint8)
        canvas[top:top + resized_h, left:left + resized_w] = crop[ys[:, None], xs[None, :]]

        def edge(x: float, y: float) -> tuple[float, float]:
            return left + (x - x1) * resized_w / cw, top + (y - y1) * resized_h / ch

        projected = [edge(px, py) for px, py in corners]

        if self.augment:
            canvas_patch = _photometric_u8(canvas[top:top + resized_h, left:left + resized_w], rng)
            canvas[top:top + resized_h, left:left + resized_w] = canvas_patch
            if rng.random() < self.hflip_prob:
                canvas = np.ascontiguousarray(canvas[:, ::-1, :])
                projected = flip_plate_quad_horiz(projected, 192.0)
                left = 192 - (left + resized_w)

        cx = sum(p[0] for p in projected) / 4.0
        cy = sum(p[1] for p in projected) / 4.0
        ex_min, ex_max = min(p[0] for p in projected), max(p[0] for p in projected)
        ey_min, ey_max = min(p[1] for p in projected), max(p[1] for p in projected)
        col, row_i = max(0, min(23, int(cx // 8))), max(0, min(15, int(cy // 8)))

        hm = np.zeros((16, 24), dtype=np.float32)
        sig_x = max(0.65, min(3.5, (ex_max - ex_min) / (6.0 * 8.0)))
        sig_y = max(0.65, min(2.5, (ey_max - ey_min) / (6.0 * 8.0)))
        draw_gaussian_2d(hm, cx / 8.0, cy / 8.0, sig_x, sig_y, max(2, int(math.ceil(3 * sig_x))), max(2, int(math.ceil(3 * sig_y))))

        cols_a, rows_a = np.arange(24), np.arange(16)
        hm_valid = (((rows_a * 8 >= top) & ((rows_a + 1) * 8 <= top + resized_h))[:, None]
                    & ((cols_a * 8 >= left) & ((cols_a + 1) * 8 <= left + resized_w))[None, :])
        hm_valid[row_i, col] = True

        corner_tgt = np.zeros((8, 16, 24), dtype=np.float32)
        corner_w = np.zeros((16, 24), dtype=np.float32)
        ring = semantic_quad(projected)
        for r in range(16):
            for c in range(24):
                qx, qy = 8 * c + 4, 8 * r + 4
                inside_quad = all(
                    (ring[(k + 1) % 4][0] - ring[k][0]) * (qy - ring[k][1])
                    - (ring[(k + 1) % 4][1] - ring[k][1]) * (qx - ring[k][0]) >= 0
                    for k in range(4)
                )
                if (r, c) == (row_i, col) or inside_quad:
                    for k, (ex, ey) in enumerate(projected):
                        corner_tgt[2 * k, r, c] = (ex - qx) / 8.0
                        corner_tgt[2 * k + 1, r, c] = (ey - qy) / 8.0
                    corner_w[r, c] = 1.0 if (r, c) == (row_i, col) else 0.5

        return _u8_hwc_to_s8_chw_float(canvas), {
            "hm": torch.from_numpy(hm),
            "hm_valid": torch.from_numpy(hm_valid),
            "corners": torch.from_numpy(corner_tgt),
            "corner_weight": torch.from_numpy(corner_w),
        }


# ------------------------------------------------------------------------------------------------
# 3. OCR DATASET (public_all_v6 = 101k plates, exact P0 gray nearest resize + corner-jitter aug)
# ------------------------------------------------------------------------------------------------
class OCRUpgradedDataset(Dataset):
    """Fast OCR dataset with corner-jitter robustness & balanced green/rare-character sampling."""

    def __init__(
        self,
        built_dir: Path,
        split: str = "internal_train",
        *,
        augment: bool = True,
        green_repeat: int = 5,
        corner_jitter_x: float = 0.045,
        corner_jitter_y: float = 0.075,
    ) -> None:
        self.root, raw_rows = _load_records(built_dir, "ocr_line32x160", split)
        self.augment = augment and (split == "internal_train")
        self.corner_jitter_x = corner_jitter_x if self.augment else 0.0
        self.corner_jitter_y = corner_jitter_y if self.augment else 0.0
        if self.augment:
            rows: list[dict[str, Any]] = []
            for r in raw_rows:
                text = r["annotation"]["text"]
                rep = green_repeat if r["dataset"] == "ccpd_green" else 1
                if r["dataset"] == "ccpd_green":
                    if len(text) >= 2 and text[1] == "F":
                        rep = max(rep, green_repeat * 2)
                    if len(text) >= 1 and text[0] != "A":
                        rep = max(rep, green_repeat * 2)
                rows.extend([r] * rep)
            self.records = rows
        else:
            self.records = raw_rows

    def __len__(self) -> int:
        return len(self.records)

    def __getitem__(self, idx: int) -> tuple[torch.Tensor, torch.Tensor]:
        rng = random.Random()
        row = self.records[idx]
        pixels = _open_rgb(self.root / row["image"]["path"])
        h, w = pixels.shape[:2]
        ann = row["annotation"]
        corners = [list(map(float, p)) for p in semantic_quad(ann["corners"])]
        frac = float(ann.get("crop_left_fraction", 0.0))
        text = ann["text"]

        if self.augment and (self.corner_jitter_x > 0 or self.corner_jitter_y > 0):
            xs = [p[0] for p in corners]
            ys = [p[1] for p in corners]
            pw, ph = max(8.0, max(xs) - min(xs)), max(4.0, max(ys) - min(ys))
            jittered = []
            for x, y in corners:
                nx = max(0.0, min(w - 1.0, x + rng.uniform(-self.corner_jitter_x, self.corner_jitter_x) * pw))
                ny = max(0.0, min(h - 1.0, y + rng.uniform(-self.corner_jitter_y, self.corner_jitter_y) * ph))
                jittered.append([nx, ny])
            try:
                crop = rectify_quad(pixels, jittered)
            except Exception:
                crop = rectify_quad(pixels, corners)
            frac = max(0.0, min(0.25, frac + rng.uniform(-0.015, 0.015)))
        else:
            crop = rectify_quad(pixels, corners)

        cut = int(round(crop.shape[1] * frac))
        if cut < crop.shape[1] - 4:
            crop = np.ascontiguousarray(crop[:, cut:])

        if self.augment:
            crop = _photometric_u8(crop, rng)

        tensor = fpga_ocr_preprocess_rgb(crop)
        seq = torch.tensor([OCR_ALPHABET.index(c) for c in text], dtype=torch.long)
        return tensor, seq


def collate_ocr(batch: list[tuple[torch.Tensor, torch.Tensor]]) -> tuple[torch.Tensor, torch.Tensor, torch.Tensor]:
    imgs = torch.stack([b[0] for b in batch])
    seqs = [b[1] for b in batch]
    lengths = torch.tensor([len(s) for s in seqs], dtype=torch.long)
    flat = torch.cat(seqs)
    return imgs, flat, lengths


# ------------------------------------------------------------------------------------------------
# 4. HELMET DATASET (2-stage domain balance + exact P0 96x96 + ConvNeXt Teacher soft logits)
# ------------------------------------------------------------------------------------------------
def _crop_helmet_p0_array(pixels: np.ndarray, crop_bbox: Sequence[int]) -> np.ndarray:
    """Bit-exact FPGA P0 helmet 96x96 nearest pixel-center fit with 128 pad."""
    h, w = pixels.shape[:2]
    x1, y1, x2, y2 = [int(v) for v in crop_bbox]
    x1, y1 = max(0, min(w - 1, x1)), max(0, min(h - 1, y1))
    x2, y2 = max(x1 + 1, min(w, x2)), max(y1 + 1, min(h, y2))
    canvas, _ = _p0_nearest_fit_rgb(pixels[y1:y2, x1:x2], (96, 96))
    return canvas


class HelmetUpgradedDataset(Dataset):
    """Domain-balanced 2-stage helmet dataset (public_all_v6 + optional rc3) with Teacher KD logits."""

    def __init__(
        self,
        built_dir: Path,
        split: str = "internal_train",
        *,
        augment: bool = True,
        domain_focus: bool = False,
        rc3_records_path: Path | None = None,
        rc3_root: Path | None = None,
        teacher_logits_path: Path | None = None,
    ) -> None:
        self.root, raw_rows = _load_records(built_dir, "helmet_roi96", split)
        self.augment = augment and (split == "internal_train")
        self.teacher_logits: dict[str, list[float]] = (
            torch.load(teacher_logits_path, map_location="cpu", weights_only=False)
            if (teacher_logits_path is not None and Path(teacher_logits_path).is_file())
            else {}
        )

        items: list[tuple[str, Path, list[int], int, str]] = []
        for r in raw_rows:
            lbl = HELMET_CLASSES[r["annotation"]["label"]]
            items.append((r["sample_id"], self.root / r["image"]["path"], [int(v) for v in r["annotation"]["crop_bbox"]], lbl, r["dataset"]))

        if rc3_records_path is not None and Path(rc3_records_path).is_file() and rc3_root is not None:
            rc3_base = Path(rc3_root)
            with Path(rc3_records_path).open("r", encoding="utf-8") as f:
                for line in f:
                    if not line.strip():
                        continue
                    r = json.loads(line)
                    if r.get("graph_id") == "helmet_roi96" and r.get("split") == split:
                        img = r["image"]
                        if img.get("source_id") == "next_project":
                            rel = img.get("path") or img.get("relative_path") or ""
                            p = rc3_base / rel
                            if p.is_file() and r["annotation"].get("label") in HELMET_CLASSES:
                                lbl = HELMET_CLASSES[r["annotation"]["label"]]
                                items.append((f"rc3:{r['sample_id']}", p, [int(v) for v in r["annotation"]["crop_bbox"]], lbl, "rc3_internal"))

        if self.augment:
            balanced: list[tuple[str, Path, list[int], int, str]] = []
            traffic_rep = 5 if domain_focus else 2
            no_helmet_rep = 2
            for it in items:
                _, _, _, lbl, ds = it
                is_traffic = ds.startswith("hf_alirahman08") or ds == "rc3_internal"
                if domain_focus and not is_traffic:
                    # Keep 1x broad regularization in stage 2 so classifier doesn't overfit small traffic sets
                    rep = 1
                else:
                    rep = traffic_rep if is_traffic else 1
                if lbl == 1:
                    rep *= no_helmet_rep
                balanced.extend([it] * rep)
            self.items = balanced
        else:
            self.items = items

    def __len__(self) -> int:
        return len(self.items)

    def __getitem__(self, idx: int) -> tuple[torch.Tensor, int, torch.Tensor, bool]:
        rng = random.Random()
        sid, path, bbox, lbl, _ = self.items[idx]
        pixels = _open_rgb(path)
        h, w = pixels.shape[:2]
        x1, y1, x2, y2 = bbox

        if self.augment:
            bw, bh = max(8, x2 - x1), max(8, y2 - y1)
            x1 = max(0, int(round(x1 + rng.uniform(-0.15, 0.15) * bw)))
            y1 = max(0, int(round(y1 + rng.uniform(-0.15, 0.15) * bh)))
            x2 = min(w, int(round(x2 + rng.uniform(-0.15, 0.15) * bw)))
            y2 = min(h, int(round(y2 + rng.uniform(-0.15, 0.15) * bh)))
            if x2 - x1 < 8 or y2 - y1 < 8:
                x1, y1, x2, y2 = bbox

        canvas = _crop_helmet_p0_array(pixels, [x1, y1, x2, y2])
        if self.augment:
            if rng.random() < 0.5:
                canvas = np.ascontiguousarray(canvas[:, ::-1, :])
            if rng.random() < 0.4:
                angle = rng.uniform(-15.0, 15.0)
                canvas = np.asarray(
                    Image.fromarray(canvas).rotate(angle, resample=Image.BILINEAR, fillcolor=(128, 128, 128)),
                    dtype=np.uint8,
                )
            canvas = _photometric_u8(canvas, rng)
            if rng.random() < 0.25:
                ew, eh = rng.randint(10, 26), rng.randint(10, 26)
                ex, ey = rng.randint(0, 96 - ew), rng.randint(0, 96 - eh)
                canvas[ey:ey + eh, ex:ex + ew] = 128

        has_t = sid in self.teacher_logits
        t_vec = torch.tensor(self.teacher_logits[sid], dtype=torch.float32) if has_t else torch.zeros(3, dtype=torch.float32)
        return _u8_hwc_to_s8_chw_float(canvas), lbl, t_vec, has_t
