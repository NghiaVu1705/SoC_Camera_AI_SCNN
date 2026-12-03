# Decision record — host demo and coarse Direction A, 03/11/2026

Written by the Claude Code session. It quotes the owner's chat message and lists the terms the session works under; it adds
no authority of its own. The terms of DECISION_RECORD_20261101.md and DECISION_RECORD_20261102.md (data rules, gate
practice, code limits, what is not done) continue unchanged; this file records only what is new.

## Owner's message (chat, 03/11/2026, excerpts, verbatim)

> "Đánh gía hướng đi sau, nếu ok dựa trên nó và hoàn thành software có thể demo trên macbook realtiem"

> "## 4. QUYẾT ĐỊNH KIẾN TRÚC ĐÃ ĐƯỢC PHÊ DUYỆT (CHỦ DỰ ÁN ĐÃ CHỐT)
> - **Quyết định:** Nâng cấp Coarse Detector của `EyeInTheSky_Next` theo **Hướng A** (tham khảo tài liệu
>   `DE_XUAT_KIEN_TRUC_COARSE_20261102.md`).
> - **Thông số mục tiêu của Detector mới:** Quy mô: Khoảng **250.000 – 500.000 tham số** (INT8 weights ≈ 250 – 500 KB).
>   Cải tiến: Thêm các nhánh trích xuất đặc trưng stride 16 và 32 để nâng vùng nhìn (receptive field) từ 79 px lên
>   **≥ 256 px**. Đảm bảo AP50 ≥ 0.40 để mở khóa cho Tracking và toàn bộ downstream."

The message also asks for: a host demo on the Mac from video file or webcam (task 1), the Direction A graph (task 2), a
two-line Vietnamese plate module on the one-line OCR (task 3) and a rule-based engine for red light, wrong way, speeding
and no helmet (task 4).

## Terms

- Direction A is implemented as a new dev graph `perception_coarse_dev_v2` in a new pinned bundle. The frozen R6 graph,
  `perception_coarse_dev_v1`, `configs/dev/scnn_graphs_v1.json`, the numeric packages, `docs/Specification.md`,
  `software/training/` and `tests/training/` stay unchanged. The only edit inside `software/ml/` is an additive second
  registry in `software/ml/dev_graphs.py`; v1 constants and behaviour stay byte-identical.
- Hardware stays PARKED: the cycle and memory effect of v2 is HOST ledger arithmetic only.
- Training follows the established gate practice (opened only while a run trains, restored to the closed sha
  4d54095ceedd7de9362af0c8 after each run). Weights are dev-only. The first run is the 512-image feasibility probe. The
  AP50 ≥ 0.40 target is a target to test, not a result.
- The host demo is not product code. Components that are not the frozen product path are declared in its run manifest:
  the 27/08 ICDC pack and the YOLO26 checkpoints from `~/Documents/1/ICDC` (AGPL-3.0; always run with `YOLO_OFFLINE=1`).
- Red light and speeding on video are heuristic demo estimates: the signal state comes from a video ROI colour read, a
  declared timeline or the keyboard, never an authoritative signal source; the speed-trap distance and limit are declared
  in the scene config, not measured. Events carry these labels.
- IMG_4150 is never opened. Evidence crops, plate strings and annotated video are written only outside the repo, marked
  TEAM_ONLY, never uploaded. Engine outputs are never used as labels.
- Nothing is committed unless the owner asks.
