"""Upgraded loss functions for all 4 EITS SCNN models.

1. CoarseCenterFocalCIoULoss:
   - Replaces unsupervised interior-box ignore holes with 2D Gaussian CenterNet heatmaps + Penalty-Reduced Focal Loss.
   - Separates motorcycle_flag BCE from vehicle objectness so motorcycle gradients aren't starved by 3,840 bg cells.
   - Strong CIoU + smooth-L1 on log-size boxes; optional IoU-aware peak weighting and Teacher KD.
2. PlateWingFocalLoss:
   - CenterNet Gaussian Focal Loss for plate center peak (16x24) + Wing Loss for sub-pixel 4-corner localization.
3. HelmetDistillLoss:
   - Class-balanced Focal Cross-Entropy (supports MixUp soft labels & label smoothing) + Teacher Logit KD.
4. OCRCTCLoss:
   - Standard CTCLoss(blank=35, zero_infinity=True) + optional mild confidence penalty against prior collapse.
"""
from __future__ import annotations

import math
from typing import Mapping

import numpy as np
import torch
from torch import Tensor, nn
from torch.nn import functional as F

from software.ml.losses import OCR_BLANK
from software.public_data.coarse_box_b import LOG_SIZE_MAX, LOG_SIZE_MIN, box_iou_terms


def draw_gaussian_2d(
    heatmap: np.ndarray,
    cx_cell: float,
    cy_cell: float,
    sigma_x: float,
    sigma_y: float,
    radius_x: int,
    radius_y: int,
) -> None:
    """In-place elementwise-max 2D elliptical Gaussian around integer center (col, row)."""
    gh, gw = heatmap.shape
    col, row = int(math.floor(cx_cell)), int(math.floor(cy_cell))
    if not (0 <= col < gw and 0 <= row < gh):
        return
    c0, c1 = max(0, col - radius_x), min(gw - 1, col + radius_x)
    r0, r1 = max(0, row - radius_y), min(gh - 1, row + radius_y)
    xs = np.arange(c0, c1 + 1, dtype=np.float32) - col
    ys = np.arange(r0, r1 + 1, dtype=np.float32) - row
    g = np.exp(-0.5 * ((xs[None, :] / max(sigma_x, 0.35)) ** 2 + (ys[:, None] / max(sigma_y, 0.35)) ** 2))
    # Ensure non-center cells are strictly < 1.0 so ONLY exact center cell is treated as positive peak (Y == 1)
    g = np.minimum(g, 0.995)
    g[row - r0, col - c0] = 1.0
    np.maximum(heatmap[r0:r1 + 1, c0:c1 + 1], g, out=heatmap[r0:r1 + 1, c0:c1 + 1])


def centernet_focal_loss(
    logits: Tensor,
    targets: Tensor,
    valid_mask: Tensor,
    *,
    alpha: float = 2.0,
    beta: float = 4.0,
    pos_quality: Tensor | None = None,
) -> Tensor:
    """Penalty-reduced focal loss (CenterNet / CornerNet) strictly respecting valid_mask.

    - Positive peaks: targets >= 0.999 (exact object centers).
      If pos_quality is supplied (e.g. blended IoU in [0.5, 1.0]), uses continuous Varifocal/QFL weighting on peaks.
    - Negative / decay cells: targets < 0.999, weighted by (1 - targets)^beta * p^alpha.
    - Normalized by max(1, num_positives) across the batch.
    """
    valid = valid_mask.to(logits.dtype)
    pos_mask = (targets >= 0.999) & valid_mask
    neg_mask = (targets < 0.999) & valid_mask

    probs = torch.sigmoid(logits).clamp(1e-6, 1.0 - 1e-6)
    num_pos = pos_mask.to(logits.dtype).sum().clamp_min(1.0)

    if pos_quality is not None:
        q = pos_quality.clamp(0.1, 1.0)
        bce_pos = F.binary_cross_entropy_with_logits(logits, q, reduction="none")
        pos_weight = (q - probs).abs().pow(alpha)
        pos_loss = (bce_pos * pos_weight * pos_mask.to(logits.dtype)).sum()
    else:
        # Stable log(sigmoid(x)) = -softplus(-x)
        log_p = F.logsigmoid(logits)
        pos_loss = (-((1.0 - probs).pow(alpha)) * log_p * pos_mask.to(logits.dtype)).sum()

    # Stable log(1 - sigmoid(x)) = -softplus(x)
    log_1mp = F.logsigmoid(-logits)
    neg_weights = (1.0 - targets).clamp(0.0, 1.0).pow(beta)
    neg_loss = (-(probs.pow(alpha)) * neg_weights * log_1mp * neg_mask.to(logits.dtype)).sum()

    return (pos_loss + neg_loss) / num_pos


class CoarseCenterFocalCIoULoss(nn.Module):
    """Upgraded coarse loss fixing interior-box FP, focal imbalance, and motorcycle_flag starvation."""

    def __init__(
        self,
        *,
        hm_weight: float = 1.0,
        ciou_weight: float = 2.0,
        l1_weight: float = 0.15,
        moto_weight: float = 0.5,
        moto_pos_weight: float = 2.0,
        rider_weight: float = 0.6,
        head_weight: float = 0.6,
        kd_hm_weight: float = 0.5,
        kd_box_weight: float = 0.5,
        use_iou_aware: bool = True,
    ) -> None:
        super().__init__()
        self.hm_weight = hm_weight
        self.ciou_weight = ciou_weight
        self.l1_weight = l1_weight
        self.moto_weight = moto_weight
        self.moto_pos_weight = moto_pos_weight
        self.rider_weight = rider_weight
        self.head_weight = head_weight
        self.kd_hm_weight = kd_hm_weight
        self.kd_box_weight = kd_box_weight
        self.use_iou_aware = use_iou_aware

    def _category_loss(
        self,
        pred_head: Tensor,
        obj_ch: int,
        box_chs: tuple[int, int, int, int],
        hm_target: Tensor,
        hm_valid: Tensor,
        box_target: Tensor,
        box_weight: Tensor,
        iou_aware_active: bool,
    ) -> tuple[Tensor, Tensor, Tensor, Tensor]:
        """Returns (hm_loss, ciou_loss, l1_loss, mean_iou)."""
        box_mask = box_weight > 0
        pred_boxes = pred_head[:, list(box_chs)].permute(0, 2, 3, 1)  # (B, H, W, 4)
        tgt_boxes = box_target.permute(0, 2, 3, 1)                     # (B, H, W, 4)

        w_sum = box_weight.sum()
        pos_quality = None
        if float(w_sum.item()) > 0:
            p_flat = pred_boxes[box_mask]
            t_flat = tgt_boxes[box_mask]
            w_flat = box_weight[box_mask]
            iou_vals, ciou_vals = box_iou_terms(p_flat, t_flat, "log", "ciou")
            ciou_loss = ((1.0 - ciou_vals) * w_flat).sum() / w_sum
            l1_per = F.smooth_l1_loss(p_flat, t_flat, beta=0.5, reduction="none").mean(dim=1)
            l1_loss = (l1_per * w_flat).sum() / w_sum
            mean_iou = iou_vals.detach().mean()

            if self.use_iou_aware and iou_aware_active:
                q_map = torch.ones_like(hm_target)
                # Blend 0.5 + 0.5*IoU so accurate boxes rank above sloppy boxes without killing early recall
                q_map[box_mask] = (0.5 + 0.5 * iou_vals.detach().clamp(0.0, 1.0)).to(q_map.dtype)
                pos_quality = q_map
        else:
            zero = pred_head.sum() * 0.0
            ciou_loss, l1_loss, mean_iou = zero, zero, zero

        hm_loss = centernet_focal_loss(
            pred_head[:, obj_ch], hm_target, hm_valid, pos_quality=pos_quality
        )
        return hm_loss, ciou_loss, l1_loss, mean_iou

    def forward(
        self,
        outputs: Mapping[str, Tensor],
        targets: Mapping[str, Tensor],
        *,
        iou_aware_active: bool = False,
        teacher_outputs: Mapping[str, Tensor] | None = None,
    ) -> tuple[Tensor, dict[str, float]]:
        v_head = outputs["vehicle_head"]
        r_head = outputs["rider_head"]

        v_hm, v_ciou, v_l1, v_iou = self._category_loss(
            v_head, 0, (2, 3, 4, 5),
            targets["veh_hm"], targets["veh_hm_valid"],
            targets["veh_box"], targets["veh_box_weight"],
            iou_aware_active,
        )

        # Separated motorcycle_flag loss on supervised positive vehicles ONLY
        moto_valid = targets["moto_valid"]
        moto_count = moto_valid.to(v_head.dtype).sum()
        if float(moto_count.item()) > 0:
            pw = torch.tensor(self.moto_pos_weight, device=v_head.device, dtype=v_head.dtype)
            moto_bce = F.binary_cross_entropy_with_logits(
                v_head[:, 1][moto_valid], targets["moto_target"][moto_valid], pos_weight=pw
            )
        else:
            moto_bce = v_head.sum() * 0.0

        r_hm, r_ciou, r_l1, r_iou = self._category_loss(
            r_head, 0, (1, 2, 3, 4),
            targets["rid_hm"], targets["rid_hm_valid"],
            targets["rid_box"], targets["rid_box_weight"],
            iou_aware_active,
        )

        h_hm, h_ciou, h_l1, h_iou = self._category_loss(
            r_head, 5, (6, 7, 8, 9),
            targets["head_hm"], targets["head_hm_valid"],
            targets["head_box"], targets["head_box_weight"],
            iou_aware_active,
        )

        total = (
            self.hm_weight * (v_hm + self.rider_weight * r_hm + self.head_weight * h_hm)
            + self.ciou_weight * (v_ciou + self.rider_weight * r_ciou + self.head_weight * h_ciou)
            + self.l1_weight * (v_l1 + self.rider_weight * r_l1 + self.head_weight * h_l1)
            + self.moto_weight * moto_bce
        )

        metrics = {
            "veh_hm": float(v_hm.detach()),
            "veh_ciou": float(v_ciou.detach()),
            "veh_iou": float(v_iou.detach()),
            "moto_bce": float(moto_bce.detach()),
            "rid_hm": float(r_hm.detach()),
            "rid_ciou": float(r_ciou.detach()),
            "head_hm": float(h_hm.detach()),
            "head_ciou": float(h_ciou.detach()),
        }

        # Optional Teacher Knowledge Distillation (soft vehicle heatmap + high-confidence boxes)
        if teacher_outputs is not None and (self.kd_hm_weight > 0 or self.kd_box_weight > 0):
            t_hm = teacher_outputs["veh_hm"]           # (B, 48, 80) in [0, 1]
            t_valid = teacher_outputs["veh_hm_valid"]  # (B, 48, 80) bool
            kd_hm = F.binary_cross_entropy_with_logits(
                v_head[:, 0], t_hm, reduction="none"
            )
            # Focus distillation on teacher-positive cells & uncertain cells (avoid overwhelming bg)
            kd_w = (0.1 + 4.0 * t_hm) * t_valid.to(v_head.dtype)
            kd_hm_loss = (kd_hm * kd_w).sum() / kd_w.sum().clamp_min(1.0)
            total = total + self.kd_hm_weight * kd_hm_loss
            metrics["kd_hm"] = float(kd_hm_loss.detach())

            if "veh_box" in teacher_outputs and "veh_box_weight" in teacher_outputs:
                tb_w = teacher_outputs["veh_box_weight"]
                tb_mask = tb_w > 0
                if bool(tb_mask.any()):
                    p_b = v_head[:, [2, 3, 4, 5]].permute(0, 2, 3, 1)[tb_mask]
                    t_b = teacher_outputs["veh_box"].permute(0, 2, 3, 1)[tb_mask]
                    w_b = tb_w[tb_mask]
                    _, t_ciou = box_iou_terms(p_b, t_b, "log", "ciou")
                    kd_box_loss = ((1.0 - t_ciou) * w_b).sum() / w_b.sum().clamp_min(1.0)
                    total = total + self.kd_box_weight * kd_box_loss
                    metrics["kd_box"] = float(kd_box_loss.detach())

        metrics["total"] = float(total.detach())
        return total, metrics


def wing_loss(pred: Tensor, target: Tensor, *, w: float = 1.0, eps: float = 0.2) -> Tensor:
    """Wing Loss (Feng et al., CVPR 2018) for sharp sub-pixel landmark/corner localization.

    Default w=1.0, eps=0.2 in stride-8 cell units equals w=8.0 px, eps=1.6 px.
    """
    diff = (pred - target).abs()
    c = w - w * math.log(1.0 + w / eps)
    return torch.where(diff < w, w * torch.log(1.0 + diff / eps), diff - c)


class PlateWingFocalLoss(nn.Module):
    """Gaussian Focal heatmap + Wing Loss on 4 plate corners across interior plate cells."""

    def __init__(self, *, hm_weight: float = 1.0, corner_weight: float = 4.0) -> None:
        super().__init__()
        self.hm_weight = hm_weight
        self.corner_weight = corner_weight

    def forward(
        self, outputs: Mapping[str, Tensor], targets: Mapping[str, Tensor]
    ) -> tuple[Tensor, dict[str, float]]:
        head = outputs["corners"]  # (B, 10, 16, 24)
        hm_loss = centernet_focal_loss(head[:, 0], targets["hm"], targets["hm_valid"])

        cw = targets["corner_weight"]  # (B, 16, 24)
        cmask = cw > 0
        if bool(cmask.any()):
            p_c = head[:, 1:9].permute(0, 2, 3, 1)[cmask]            # (N, 8)
            t_c = targets["corners"].permute(0, 2, 3, 1)[cmask]      # (N, 8)
            w_c = cw[cmask]                                          # (N,)
            wl = wing_loss(p_c, t_c, w=1.0, eps=0.2).mean(dim=1)
            corner_loss = (wl * w_c).sum() / w_c.sum().clamp_min(1.0)
            # Mean Euclidean corner error in letterboxed pixels (stride=8)
            dp = (p_c.detach() - t_c).view(-1, 4, 2) * 8.0
            err_px = float(torch.linalg.norm(dp, dim=-1).mean().item())
        else:
            corner_loss = head.sum() * 0.0
            err_px = 0.0

        total = self.hm_weight * hm_loss + self.corner_weight * corner_loss
        return total, {
            "total": float(total.detach()),
            "hm": float(hm_loss.detach()),
            "wing": float(corner_loss.detach()),
            "corner_err_px": err_px,
        }


class HelmetDistillLoss(nn.Module):
    """Class-balanced Focal CE (with MixUp/label smoothing) + optional Teacher Logit KD."""

    def __init__(
        self,
        *,
        class_weights: tuple[float, float, float] = (1.0, 2.0, 1.0),
        gamma: float = 1.5,
        label_smoothing: float = 0.05,
        kd_alpha: float = 0.5,
        kd_temp: float = 3.0,
    ) -> None:
        super().__init__()
        self.register_buffer("class_weights", torch.tensor(class_weights, dtype=torch.float32))
        self.gamma = gamma
        self.label_smoothing = label_smoothing
        self.kd_alpha = kd_alpha
        self.kd_temp = kd_temp

    def forward(
        self,
        student_logits: Tensor,
        targets: Tensor,
        *,
        soft_targets: Tensor | None = None,
        teacher_logits: Tensor | None = None,
        teacher_mask: Tensor | None = None,
    ) -> tuple[Tensor, dict[str, float]]:
        # student_logits: (B, 3)
        cw = self.class_weights.to(student_logits.device, student_logits.dtype)
        log_p = F.log_softmax(student_logits, dim=-1)
        probs = log_p.exp()

        if soft_targets is not None:
            # MixUp soft targets (B, 3)
            ce = -(soft_targets * log_p * cw[None, :]).sum(dim=-1)
            pt = (soft_targets * probs).sum(dim=-1).clamp(1e-6, 1.0)
            cls_loss = (((1.0 - pt).pow(self.gamma)) * ce).mean()
        else:
            # Hard labels with label smoothing on active classes (0, 1) only
            num_cls = student_logits.shape[-1]
            one_hot = F.one_hot(targets, num_classes=num_cls).to(student_logits.dtype)
            if self.label_smoothing > 0:
                smooth = torch.zeros_like(one_hot)
                smooth[:, 0] = 0.5
                smooth[:, 1] = 0.5
                is_01 = (targets < 2).unsqueeze(-1)
                y = torch.where(is_01, (1.0 - self.label_smoothing) * one_hot + self.label_smoothing * smooth, one_hot)
            else:
                y = one_hot
            ce = -(y * log_p * cw[None, :]).sum(dim=-1)
            pt = probs.gather(1, targets[:, None]).squeeze(1).clamp(1e-6, 1.0)
            cls_loss = (((1.0 - pt).pow(self.gamma)) * ce).mean()

        if teacher_logits is not None and self.kd_alpha > 0:
            T = self.kd_temp
            kl_per = F.kl_div(
                F.log_softmax(student_logits / T, dim=-1),
                F.softmax(teacher_logits.detach() / T, dim=-1),
                reduction="none",
            ).sum(dim=-1) * (T * T)
            if teacher_mask is not None:
                m = teacher_mask.to(student_logits.dtype)
                if float(m.sum()) > 0.0:
                    kd_loss = (kl_per * m).sum() / m.sum()
                    total = (1.0 - self.kd_alpha) * cls_loss + self.kd_alpha * kd_loss
                    return total, {"total": float(total.detach()), "cls": float(cls_loss.detach()), "kd": float(kd_loss.detach())}
            else:
                kd_loss = kl_per.mean()
                total = (1.0 - self.kd_alpha) * cls_loss + self.kd_alpha * kd_loss
                return total, {"total": float(total.detach()), "cls": float(cls_loss.detach()), "kd": float(kd_loss.detach())}

        return cls_loss, {"total": float(cls_loss.detach()), "cls": float(cls_loss.detach())}


class OCRCTCLoss(nn.Module):
    """CTC loss with mild entropy regularization to prevent greedy prior collapse."""

    def __init__(self, *, entropy_weight: float = 0.01) -> None:
        super().__init__()
        self.ctc = nn.CTCLoss(blank=OCR_BLANK, reduction="mean", zero_infinity=True)
        self.entropy_weight = entropy_weight

    def forward(
        self,
        logits_tnc: Tensor,
        targets_flat: Tensor,
        target_lengths: Tensor,
    ) -> tuple[Tensor, dict[str, float]]:
        T, B, _ = logits_tnc.shape
        log_probs = F.log_softmax(logits_tnc.float(), dim=-1)
        input_lengths = torch.full((B,), T, dtype=torch.long, device=logits_tnc.device)
        ctc_loss = self.ctc(log_probs, targets_flat, input_lengths, target_lengths)
        if self.entropy_weight > 0:
            probs = log_probs.exp()
            # Maximize entropy slightly on non-blank distribution / penalize over-peaked prior collapse
            entropy = -(probs * log_probs).sum(dim=-1).mean()
            total = ctc_loss - self.entropy_weight * entropy
        else:
            total = ctc_loss
        return total, {"total": float(total.detach()), "ctc": float(ctc_loss.detach())}
