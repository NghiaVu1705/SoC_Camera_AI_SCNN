r"""Demo on a real video: coarse detection (FP32 dev graph) + tracker v2, optional helmet/plate/OCR on the detections.

DEMO ONLY. Decoding is the plain peak/NMS decoder of ``software.public_data.decode`` (the contract decoder
``software.ml.coarse_decode`` is bound to the historical R6 graph identity and holds the dev graph); the tracker is
``software.ml.traffic_tracker_v2``. No detection or tracking quality is measured (no ground truth); the summary holds
proxy counts only and never a plate string. Frames are read and written by ffmpeg; the session running this never
views them. The coarse graph runs cold on every frame, as it was trained (sequence_frames 1). The project holdout
video (IMG_4150) is refused.

Helmet: heads decoded by the coarse rider head are classified by the helmet graph; a head is attached to the confirmed
motorcycle track whose box (widened upwards) contains its centre, and the track shows the majority vote of its heads
over the frames. Plates: vehicle ROI -> plate graph (arg-max cell) -> rectified line -> OCR graph (greedy CTC); the
text is drawn only with ``--plate-text``.

    .venv/bin/python -B -m software.public_data.demo_video --video data/raw/scnn_video_development_v1/IMG_4148.MOV \
        --coarse <state.pt> --start 120 --seconds 40 --out <new mp4 outside the repo>

``--graph perception_coarse_dev_v2`` loads the --coarse weights into the Direction A coarse graph (``coarse_graph_v2``),
``--graph perception_coarse_dev_a90`` / ``perception_coarse_dev_a95`` into a PM1-budgeted one (``coarse_graph_pm1``);
without it the weights go into the v1 graph, as before. The summary's ``weights.coarse.graph`` names the graph used.

``--box-encoding {linear,log}`` says how the size channels of the --coarse weights are encoded (Direction B/C weights:
``log``). Without it the encoding recorded next to the state (the run's summary.json or direction_b_options.json, or a qat_record.json) is used; a flag
that contradicts the record is refused, and a state with no record is read as ``linear`` with a warning (audit fix
07/11/2026: log-encoded sizes decoded as linear give boxes a few pixels wide and the demo drew them without a word).
``weights.coarse`` records ``box_encoding``, ``box_encoding_source`` (record, argument or default_no_record) and
``box_encoding_record``.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import time

import numpy as np
from PIL import Image, ImageDraw, ImageFont
import torch

from software.ml.model import FrameContext

from .coarse_box_b import BOX_ENCODINGS, encoding_fields, resolve_box_encoding_cli
from .coarse_graphs import COARSE_GRAPH_IDS, build_graph_model
from .decode import decode_category, to_source
from .render import letterbox_geometry, render_coarse
from .train_public import load_state, resolve_graph

PALETTE = [(230, 25, 75), (60, 180, 75), (255, 225, 25), (0, 130, 200), (245, 130, 48), (145, 30, 180),
           (70, 240, 240), (240, 50, 230), (210, 245, 60), (250, 190, 212), (0, 128, 128), (220, 190, 255)]
VN_PLATE = re.compile(r"^[0-9]{2}[A-Z][A-Z0-9]?[0-9]{4,5}$")
HELMET_NAMES = ("mũ", "không mũ", "?")
VEHICLE_NAMES = {"motorcycle": "xe máy", "other_vehicle": "ô tô/khác"}


def sha256_file(path: Path) -> str:
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def probe(video: Path) -> tuple[int, int, float, int | None]:
    out = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                   "stream=width,height,r_frame_rate:stream_side_data=rotation", "-of", "json", str(video)])
    stream = json.loads(out)["streams"][0]
    num, den = (int(v) for v in stream["r_frame_rate"].split("/"))
    rotation = next((int(s["rotation"]) for s in stream.get("side_data_list", []) if "rotation" in s), None)
    return int(stream["width"]), int(stream["height"]), num / den, rotation


def crop_tensor(frame: np.ndarray, box: list[float], graph: str) -> torch.Tensor:
    from software.ml.preprocess import preprocess_crop
    x1, y1, x2, y2 = (int(round(v)) for v in box)
    crop = frame[max(0, y1):max(y1 + 1, y2), max(0, x1):max(x1 + 1, x2)]
    buffer = io.BytesIO()
    Image.fromarray(crop).save(buffer, format="PNG")
    return preprocess_crop(buffer.getvalue(), graph, expected_wh=(crop.shape[1], crop.shape[0])).tensor_chw


def plate_quad_in_roi(frame: np.ndarray, box: list[float], plate_model, device) -> tuple[list | None, float]:
    """ROI letterbox (nearest, as the plate loader) -> arg-max objectness cell -> its four corners in frame pixels."""
    from software.ml.scnn_dataset import _fit
    x1, y1, x2, y2 = (int(round(v)) for v in box)
    x1, y1, x2, y2 = max(0, x1), max(0, y1), min(frame.shape[1], x2), min(frame.shape[0], y2)
    cw, ch = x2 - x1, y2 - y1
    if cw < 24 or ch < 16:
        return None, 0.0
    resized_w, resized_h, left, top = _fit(cw, ch, (192, 128))
    xs = ((2 * np.arange(resized_w, dtype=np.int64) + 1) * cw) // (2 * resized_w)
    ys = ((2 * np.arange(resized_h, dtype=np.int64) + 1) * ch) // (2 * resized_h)
    canvas = np.full((128, 192, 3), 128, dtype=np.uint8)
    canvas[top:top + resized_h, left:left + resized_w] = frame[y1:y2, x1:x2][ys[:, None], xs[None, :]]
    tensor = torch.from_numpy(((canvas.astype(np.float32) - 128) / 128).transpose(2, 0, 1).copy())[None].to(device)
    with torch.no_grad():
        corners_head = plate_model(tensor).outputs["corners"][0].float().cpu()
    heat = torch.sigmoid(corners_head[0])
    score, flat = float(heat.max()), int(torch.argmax(heat))
    row, col = divmod(flat, 24)
    quad = []
    for i in range(4):
        ex = float(corners_head[1 + 2 * i, row, col]) * 8 + 8 * col + 4
        ey = float(corners_head[2 + 2 * i, row, col]) * 8 + 8 * row + 4
        quad.append([x1 + (ex - left) * cw / resized_w, y1 + (ey - top) * ch / resized_h])
    return quad, score


def refine_roi(quad: list[list[float]], width: int, height: int) -> list[float] | None:
    """Second-pass ROI: max(3.0 plate widths, 3.75 plate heights) wide at the 3:2 ROI aspect, centred on the pass-1
    plate (inside the 2.0-5.0 plate-width range of the training ROIs, mean 3.5; a vehicle box is often far wider), and
    clipped to the frame."""
    xs, ys = [p[0] for p in quad], [p[1] for p in quad]
    pw, ph = max(xs) - min(xs), max(ys) - min(ys)
    if pw < 4 or ph < 2:
        return None
    roi_w = max(3.0 * pw, 2.5 * 1.5 * ph)
    roi_h = roi_w * 128 / 192
    cx, cy = (max(xs) + min(xs)) / 2, (max(ys) + min(ys)) / 2
    x1, y1 = max(0.0, cx - roi_w / 2), max(0.0, cy - roi_h / 2)
    x2, y2 = min(float(width), cx + roi_w / 2), min(float(height), cy + roi_h / 2)
    return [x1, y1, x2, y2] if x2 - x1 >= 24 and y2 - y1 >= 16 else None


def read_plate(frame: np.ndarray, box: list[float], plate_model, ocr_model, device, threshold: float,
               refine: bool = True) -> tuple[list | None, str | None]:
    """Vehicle ROI -> plate quad (arg-max cell >= threshold; optional second pass on a tight ROI) -> rectified line(s)
    -> greedy CTC text. Demo only."""
    from software.ml.losses import OCR_ALPHABET
    from software.training.evaluate import greedy_ctc_decode
    from .encoders import encode_ocr_quad
    quad, score = plate_quad_in_roi(frame, box, plate_model, device)
    if quad is None or score < threshold:
        return None, None
    if refine:
        roi2 = refine_roi(quad, frame.shape[1], frame.shape[0])
        if roi2 is not None:
            quad2, _ = plate_quad_in_roi(frame, roi2, plate_model, device)
            quad = quad2 or quad
    if ocr_model is None:
        return quad, None
    texts = []
    for line_quad in plate_lines(quad):
        try:
            line, _, _, _ = encode_ocr_quad(frame, line_quad, "0")
        except Exception:          # degenerate predicted quad: no reading this frame
            return quad, None
        with torch.no_grad():
            logits = ocr_model(line[None].to(device)).outputs["ctc_logits_tnc"][:, 0].float().cpu()
        texts.append("".join(OCR_ALPHABET[i] for i in greedy_ctc_decode(logits)))
    return quad, "".join(texts)


def plate_lines(quad: list[list[float]]) -> list[list[list[float]]]:
    """One-line plate (width/height >= 2.6, e.g. VN car 520x110 mm) -> [quad]; otherwise two lines (VN motorcycle
    190x140 mm, square car plate 330x165 mm) -> top and bottom halves, read in that order."""
    from .encoders import semantic_quad
    tl, tr, br, bl = (np.asarray(p, dtype=np.float64) for p in semantic_quad(quad))
    width = (np.linalg.norm(tr - tl) + np.linalg.norm(br - bl)) / 2
    height = (np.linalg.norm(bl - tl) + np.linalg.norm(br - tr)) / 2
    if height <= 0 or width / height >= 2.6:
        return [quad]
    ml, mr = (tl + bl) / 2, (tr + br) / 2
    return [[tl.tolist(), tr.tolist(), mr.tolist(), ml.tolist()], [ml.tolist(), mr.tolist(), br.tolist(), bl.tolist()]]


def refuse_holdout(video: Path) -> None:
    """The project holdout (IMG_4150) is never processed: checked on the given path and on the resolved target of any
    symlink, before the file is opened. A renamed copy cannot be recognised without reading it."""
    for text in (str(video), str(Path(video).resolve())):
        if "IMG_4150" in text.upper():
            raise SystemExit("IMG_4150 is the project holdout: refused")


def main() -> None:
    from .tracking_eval import PIPELINES, TrackPipeline
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--video", type=Path, required=True)
    parser.add_argument("--coarse", type=Path, required=True)
    parser.add_argument("--graph", choices=COARSE_GRAPH_IDS, help="graph of the --coarse weights (default: v1)")
    parser.add_argument("--box-encoding", choices=BOX_ENCODINGS, default=None,
                        help="size channels of the --coarse weights: linear or Direction B/C log (default: the encoding "
                             "recorded next to --coarse, else linear with a warning); a value that contradicts the "
                             "record is refused")
    parser.add_argument("--helmet", type=Path)
    parser.add_argument("--plate", type=Path)
    parser.add_argument("--ocr", type=Path)
    parser.add_argument("--start", type=float, default=0.0)
    parser.add_argument("--seconds", type=float, default=30.0)
    parser.add_argument("--pipeline", default="agnostic_vote_byte",
                        help=f"tracking pipeline of tracking_eval ({', '.join(PIPELINES)}) or a JSON file of its parameters")
    parser.add_argument("--threshold", type=float, help="override: vehicle score to start/keep a detection (high)")
    parser.add_argument("--low-threshold", type=float, help="override: second threshold that only continues tracks")
    parser.add_argument("--nms", type=float, help="override: NMS IoU")
    parser.add_argument("--max-gap", type=float, help="override: seconds a track may coast")
    parser.add_argument("--iou-min", type=float, help="override: association IoU")
    parser.add_argument("--min-hits", type=int, help="override: observations before the tracker confirms a track")
    parser.add_argument("--min-observed", type=int, help="override: observations before a track is drawn and counted")
    parser.add_argument("--head-threshold", type=float, default=0.5)
    parser.add_argument("--plate-threshold", type=float, default=0.5)
    parser.add_argument("--plate-text", action="store_true", help="draw the OCR text in the video (never in the JSON)")
    parser.add_argument("--all-heads", action="store_true", help="also draw heads not attached to a motorcycle track")
    parser.add_argument("--no-video", action="store_true", help="statistics only (tuning); no mp4 is written")
    parser.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    refuse_holdout(args.video)
    summary_path = args.out.with_suffix(".json")
    if args.out.exists() or summary_path.exists():
        raise SystemExit("--out (or its .json) exists; choose a new file")
    if not args.out.parent.is_dir():
        raise SystemExit("the directory of --out does not exist")
    box_encoding, encoding_provenance = resolve_box_encoding_cli(args.coarse, args.box_encoding, error=parser.error)
    params = dict(PIPELINES[args.pipeline]) if args.pipeline in PIPELINES else json.loads(Path(args.pipeline).read_text())
    for key, value in (("high", args.threshold), ("low", args.low_threshold), ("nms", args.nms),
                       ("max_gap", args.max_gap), ("iou_min", args.iou_min), ("min_hits", args.min_hits),
                       ("min_observed", args.min_observed)):
        if value is not None:
            params[key] = value
    floor = min(v for v in (params["high"], params.get("low")) if v is not None)
    width, height, fps, rotation = probe(args.video)
    geometry = letterbox_geometry(width, height)
    device = torch.device(args.device)
    models, weights = {}, {}
    for name, graph, path in (("coarse", resolve_graph("perception_coarse", args.graph), args.coarse),
                              ("helmet", "helmet_roi96_dev_v1", args.helmet),
                              ("plate", "plate_roi128x192_dev_v1", args.plate), ("ocr", "ocr_line32x160_dev_v1", args.ocr)):
        if path is None:
            continue
        model = build_graph_model(graph)
        load_state(model, path)
        models[name] = model.eval().to(device)
        weights[name] = {"graph": graph, "path": str(path), "sha256": sha256_file(path)}
    weights["coarse"].update(encoding_fields(encoding_provenance))
    pipeline = TrackPipeline(params, fps=fps)
    reader = subprocess.Popen(["ffmpeg", "-v", "error", "-noautorotate", "-ss", str(args.start), "-t", str(args.seconds),
                               "-i", str(args.video), "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], stdout=subprocess.PIPE)
    writer = None if args.no_video else subprocess.Popen(
        ["ffmpeg", "-v", "error", "-f", "rawvideo", "-pix_fmt", "rgb24", "-s", f"{width}x{height}", "-r", f"{fps}", "-i",
         "-", "-c:v", "libx264", "-pix_fmt", "yuv420p", "-crf", "22", str(args.out)], stdin=subprocess.PIPE)
    try:
        font = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf", max(16, height // 48))
        big = ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf", max(20, height // 34))
    except OSError:
        font = big = ImageFont.load_default()
    frame_bytes = width * height * 3
    plate_stats, helmet_votes = Counter(), Counter()
    track_helmet: dict[int, Counter] = defaultdict(Counter)
    per_frame = []
    started = time.monotonic()
    index = 0
    while True:
        chunk = reader.stdout.read(frame_bytes)
        if len(chunk) < frame_bytes:
            break
        frame = np.frombuffer(chunk, dtype=np.uint8).reshape(height, width, 3)
        chw, _, _ = render_coarse(frame)
        x = torch.from_numpy(chw.astype(np.float32) / np.float32(128))[None].to(device)
        context = FrameContext(epoch="demo", frame_id=index, pts_ns=int(round(index * 1e9 / fps)),
                               reset_reason="cold_each_frame_as_trained")
        with torch.no_grad():
            outputs = models["coarse"](x, state=None, frame=context).outputs
        raw = []
        for det in decode_category(outputs, "vehicle", threshold=floor, nms_iou=0.7, box_encoding=box_encoding):
            box = to_source(det["bbox"], geometry, width, height)
            if box[2] - box[0] >= 4 and box[3] - box[1] >= 4:
                raw.append({"bbox": box, "score": float(det["score"]), "moto": float(det["motorcycle"])})
        shown = [t for t in pipeline.step(raw, index, args.start + index / fps, frame_height=height)
                 if t["observed"] or t["misses"] <= params.get("show_coast_frames", 10)]
        heads = []
        if "helmet" in models:
            for det in decode_category(outputs, "head", threshold=args.head_threshold, nms_iou=0.4,
                                       box_encoding=box_encoding):
                box = to_source(det["bbox"], geometry, width, height)
                if box[2] - box[0] >= 6 and box[3] - box[1] >= 6:
                    heads.append({"bbox": box, "score": det["score"]})
        image = Image.fromarray(frame.copy())
        draw = ImageDraw.Draw(image)
        for head in heads:
            crop = crop_tensor(frame, head["bbox"], "helmet_roi96")[None].to(device)
            with torch.no_grad():
                logits = models["helmet"](crop).outputs["logits"].reshape(-1).float().cpu()
            head["cls"] = int(torch.argmax(logits))
            helmet_votes[head["cls"]] += 1
            cx, cy = (head["bbox"][0] + head["bbox"][2]) / 2, (head["bbox"][1] + head["bbox"][3]) / 2
            for track in shown:
                x1, y1, x2, y2 = track["bbox"]
                if track["class_label"] == "motorcycle" and x1 <= cx <= x2 and y1 - 0.6 * (y2 - y1) <= cy <= y2:
                    track_helmet[track["track_id"]][head["cls"]] += 1
                    head["track"] = track["track_id"]
                    break
            if "track" in head or args.all_heads:   # unattached heads are mostly false positives of the weak head channel
                color = (0, 200, 0) if head["cls"] == 0 else ((230, 0, 0) if head["cls"] == 1 else (200, 200, 200))
                draw.rectangle(head["bbox"], outline=color, width=2)
        now = Counter()
        for track in shown:
            now[track["class_label"]] += 1
            color = PALETTE[track["track_id"] % len(PALETTE)]
            x1, y1, x2, y2 = track["bbox"]
            draw.rectangle([x1, y1, x2, y2], outline=color, width=3 if track["observed"] else 1)
            label = f"#{track['track_id']} {VEHICLE_NAMES[track['class_label']]}"
            votes = track_helmet.get(track["track_id"])
            if votes:
                label += " " + HELMET_NAMES[votes.most_common(1)[0][0]]
            draw.text((x1 + 2, max(0, y1 - font.size - 4)), label, fill=color, font=font)
            if "plate" in models and track["observed"] and y2 - y1 >= 60:
                quad, text = read_plate(frame, track["bbox"], models["plate"], models.get("ocr"), device,
                                        args.plate_threshold)
                plate_stats["vehicle_rois"] += 1
                if quad is not None:
                    plate_stats["plates_found"] += 1
                    draw.polygon([tuple(p) for p in quad], outline=(255, 255, 0))
                    if text:
                        plate_stats["texts"] += 1
                        plate_stats["texts_matching_vn_pattern"] += int(bool(VN_PLATE.match(text)))
                        if args.plate_text:
                            draw.text((quad[3][0], quad[3][1] + 2), text, fill=(255, 255, 0), font=font)
        counted = Counter(pipeline.counted.values())
        panel = [f"Đang thấy: xe máy {now['motorcycle']} | ô tô/khác {now['other_vehicle']}",
                 f"Đã đếm: xe máy {counted['motorcycle']} | ô tô/khác {counted['other_vehicle']} | tổng {sum(counted.values())}",
                 f"EyeInTheSky SCNN demo, HOST FP32, trọng số dev (dữ liệu công khai), khung {index}"]
        box_h = len(panel) * (big.size + 8) + 12
        draw.rectangle([0, 0, width, box_h], fill=(0, 0, 0))
        for k, text in enumerate(panel):
            draw.text((12, 6 + k * (big.size + 8)), text, fill=(255, 255, 255) if k < 2 else (190, 190, 190),
                      font=big if k < 2 else font)
        if writer is not None:
            writer.stdin.write(np.asarray(image, dtype=np.uint8).tobytes())
        per_frame.append({"raw": len(raw), "shown": len(shown), "observed": sum(t["observed"] for t in shown),
                          "now_motorcycle": now["motorcycle"], "now_other": now["other_vehicle"],
                          "heads": len(heads), "heads_on_tracks": sum(1 for h in heads if "track" in h)})
        index += 1
    reader.stdout.close()
    reader_rc = reader.wait()
    writer_rc = 0
    if writer is not None:
        writer.stdin.close()
        writer_rc = writer.wait()
    if reader_rc != 0 or writer_rc != 0 or index == 0:
        raise SystemExit(f"ffmpeg failed or no frames: reader rc {reader_rc}, writer rc {writer_rc}, frames {index}")
    elapsed = time.monotonic() - started
    lengths = sorted(pipeline.observed[t] for t in pipeline.counted)
    votes_by_class = Counter(HELMET_NAMES[v.most_common(1)[0][0]] for v in track_helmet.values())
    head = subprocess.run(["git", "rev-parse", "HEAD"], capture_output=True, text=True).stdout.strip()
    ffmpeg_version = subprocess.run(["ffmpeg", "-version"], capture_output=True, text=True).stdout.split("\n")[0]
    summary = {"schema": "EITS_PUBLIC_DEMO_3", "video": str(args.video), "video_rotation_side_data": rotation,
               "start_s": args.start, "seconds_requested": args.seconds, "frames": index, "fps_source": fps,
               "processing_seconds": elapsed, "processing_fps": index / elapsed if elapsed else None,
               "weights": weights, "pipeline": params, "pipeline_name": args.pipeline,
               "thresholds": {"head": args.head_threshold, "plate": args.plate_threshold},
               "counted_vehicles_by_class": dict(Counter(pipeline.counted.values())),
               "counting_rule": pipeline.counting_rule(),
               "counted_track_observations": ({"median": lengths[len(lengths) // 2], "max": lengths[-1]} if lengths else None),
               "tracker_births": pipeline.stats["births"],
               "births_per_minute": pipeline.stats["births"] / max(1e-9, index / fps / 60),
               "shown_per_frame": {"mean": float(np.mean([r["shown"] for r in per_frame])),
                                   "observed_mean": float(np.mean([r["observed"] for r in per_frame]))},
               "raw_detections_per_frame": float(np.mean([r["raw"] for r in per_frame])),
               "heads": {"decoded": sum(r["heads"] for r in per_frame),
                         "attached_to_tracks": sum(r["heads_on_tracks"] for r in per_frame),
                         "head_predictions": {"helmet": helmet_votes[0], "no_helmet": helmet_votes[1],
                                              "unverifiable": helmet_votes[2]},
                         "tracks_by_majority_helmet_vote": dict(votes_by_class)},
               "plate_ocr_counts": dict(plate_stats), "plate_text_drawn": bool(args.plate_text),
               "low_score_detections_kept": pipeline.stats["low_score_detections_kept"],
               "low_score_births_refused": pipeline.stats["low_score_births_refused"],
               "low_score_continuations_refused": pipeline.stats["low_score_continuations_refused"],
               "dropped_for_track_cap": pipeline.stats["dropped_for_track_cap"], "video_written": not args.no_video,
               "device": str(device), "git_head": head, "ffmpeg": ffmpeg_version,
               "scope": "DEMO on a real unlabelled video; proxy counts only; no detection/tracking quality measured "
                        "(see tracking_eval for the HELMET ground-truth scores); dev weights; closes no gate"}
    print(json.dumps(summary, indent=1, sort_keys=True))
    summary_path.write_text(json.dumps(summary, indent=1, sort_keys=True) + "\n")


if __name__ == "__main__":
    main()
