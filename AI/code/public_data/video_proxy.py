r"""Run the trained dev graphs on sampled frames of an UNLABELLED project video and report proxy statistics only.

No ground truth exists for these frames, so nothing here is an accuracy: the report holds counts per frame and per
second (vehicle detections by class, heads and their helmet classes, plates found per vehicle ROI, the share of OCR
readings that match the Vietnamese plate pattern) and the activity series used to pick a demo window. No image and no
plate string is written anywhere; the session running this never views a frame. The project holdout video (IMG_4150)
is refused.

    .venv/bin/python -B -m software.public_data.video_proxy --video data/raw/scnn_video_development_v1/IMG_4148.MOV \
        --coarse <state> --helmet <state> --plate <state> --ocr <state> --every 30 --out <new report.json>

``--graph perception_coarse_dev_v2`` loads the --coarse weights into the Direction A coarse graph (``coarse_graph_v2``),
``--graph perception_coarse_dev_a90`` / ``perception_coarse_dev_a95`` into a PM1-budgeted one (``coarse_graph_pm1``);
without it the weights go into the v1 graph, as before. The report's ``weights.coarse.graph`` names the graph used.

``--box-encoding {linear,log}`` says how the size channels of the --coarse weights are encoded (Direction B/C weights:
``log``). Without it the encoding recorded next to the state (the run's summary.json or direction_b_options.json, or a qat_record.json) is used; a flag
that contradicts the record is refused, and a state with no record is read as ``linear`` with a warning (audit fix
07/11/2026: log-encoded sizes decoded as linear drop vehicles under the 4 px filter and heads under the 6 px filter, and
the counts looked plausible). ``weights.coarse`` records ``box_encoding``, ``box_encoding_source`` (record, argument or
default_no_record) and ``box_encoding_record``.
"""
from __future__ import annotations

import argparse
from collections import Counter
import json
from pathlib import Path
import subprocess
import time

import numpy as np
import torch

from software.ml.model import FrameContext

from .coarse_box_b import BOX_ENCODINGS, encoding_fields, resolve_box_encoding_cli
from .coarse_graphs import COARSE_GRAPH_IDS, build_graph_model
from .decode import decode_category, nms, to_source
from .demo_video import VN_PLATE, crop_tensor, probe, read_plate, refuse_holdout, sha256_file
from .render import letterbox_geometry, render_coarse
from .train_public import load_state, resolve_graph


def main() -> None:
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
    parser.add_argument("--every", type=int, default=30, help="process one frame in N")
    parser.add_argument("--threshold", type=float, default=0.5)
    parser.add_argument("--head-threshold", type=float, default=0.5)
    parser.add_argument("--plate-threshold", type=float, default=0.5)
    parser.add_argument("--window", type=float, default=60.0, help="seconds of the suggested demo window")
    parser.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    parser.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    refuse_holdout(args.video)
    if args.out.exists():
        raise SystemExit("--out exists; choose a new file")
    if not args.out.parent.is_dir():
        raise SystemExit("the directory of --out does not exist")
    box_encoding, encoding_provenance = resolve_box_encoding_cli(args.coarse, args.box_encoding, error=parser.error)
    width, height, fps, _ = probe(args.video)
    geometry = letterbox_geometry(width, height)
    device = torch.device(args.device)
    models, weights = {}, {}
    for name, graph, path in (("coarse", resolve_graph("perception_coarse", args.graph), args.coarse),
                              ("helmet", "helmet_roi96_dev_v1", args.helmet),
                              ("plate", "plate_roi128x192_dev_v1", args.plate), ("ocr", "ocr_line32x160_dev_v1", args.ocr)):
        if path is not None:
            model = build_graph_model(graph)
            load_state(model, path)
            models[name] = model.eval().to(device)
            weights[name] = {"graph": graph, "path": str(path), "sha256": sha256_file(path)}
    weights["coarse"].update(encoding_fields(encoding_provenance))
    reader = subprocess.Popen(["ffmpeg", "-v", "error", "-noautorotate", "-i", str(args.video), "-vf",
                               f"select=not(mod(n\\,{args.every}))", "-vsync", "0", "-f", "rawvideo", "-pix_fmt", "rgb24",
                               "-"], stdout=subprocess.PIPE)
    frame_bytes = width * height * 3
    per_frame, totals, helmet = [], Counter(), Counter()
    started = time.monotonic()
    index = 0
    while True:
        chunk = reader.stdout.read(frame_bytes)
        if len(chunk) < frame_bytes:
            break
        frame = np.frombuffer(chunk, dtype=np.uint8).reshape(height, width, 3)
        chw, _, _ = render_coarse(frame)
        x = torch.from_numpy(chw.astype(np.float32) / np.float32(128))[None].to(device)
        with torch.no_grad():
            outputs = models["coarse"](x, state=None, frame=FrameContext(epoch=f"proxy{index}", frame_id=0, pts_ns=0,
                                                                          reset_reason="cold_each_frame_as_trained")).outputs
        vehicles = []
        for det in decode_category(outputs, "vehicle", threshold=args.threshold, box_encoding=box_encoding):
            box = to_source(det["bbox"], geometry, width, height)
            if box[2] - box[0] >= 4 and box[3] - box[1] >= 4:
                vehicles.append({"bbox": box, "score": det["score"], "moto": det["motorcycle"] >= 0.5})
        vehicles = nms(vehicles, 0.5)
        riders = decode_category(outputs, "rider", threshold=args.head_threshold, nms_iou=0.4, box_encoding=box_encoding)
        row = {"t": index * args.every / fps, "vehicles": len(vehicles), "motorcycles": sum(v["moto"] for v in vehicles),
               "riders": len(riders), "heads": 0, "plates": 0, "texts": 0, "vn_pattern": 0}
        if "helmet" in models:
            for det in decode_category(outputs, "head", threshold=args.head_threshold, nms_iou=0.4,
                                       box_encoding=box_encoding):
                box = to_source(det["bbox"], geometry, width, height)
                if box[2] - box[0] < 6 or box[3] - box[1] < 6:
                    continue
                with torch.no_grad():
                    logits = models["helmet"](crop_tensor(frame, box, "helmet_roi96")[None].to(device)).outputs["logits"]
                helmet[int(torch.argmax(logits.reshape(-1)))] += 1
                row["heads"] += 1
        if "plate" in models:
            for v in vehicles:
                if v["bbox"][3] - v["bbox"][1] < 60:
                    continue
                totals["vehicle_rois_for_plates"] += 1
                quad, text = read_plate(frame, v["bbox"], models["plate"], models.get("ocr"), device, args.plate_threshold)
                if quad is not None:
                    row["plates"] += 1
                    if text:
                        row["texts"] += 1
                        row["vn_pattern"] += int(bool(VN_PLATE.match(text)))
        per_frame.append(row)
        index += 1
    reader.stdout.close()
    if reader.wait() != 0 or index == 0:
        raise SystemExit(f"ffmpeg failed or no frames ({index})")
    elapsed = time.monotonic() - started
    keys = ("vehicles", "motorcycles", "riders", "heads", "plates", "texts", "vn_pattern")
    stats = {k: {"total": int(sum(r[k] for r in per_frame)), "mean_per_frame": float(np.mean([r[k] for r in per_frame])),
                 "frames_with_any": int(sum(1 for r in per_frame if r[k]))} for k in keys}
    span = max(1, int(round(args.window / (args.every / fps))))
    activity = [r["vehicles"] for r in per_frame]
    best_start, best_score = 0, -1.0
    for start in range(0, max(1, len(activity) - span + 1)):
        score = float(np.median(activity[start:start + span]))
        if score > best_score:
            best_start, best_score = start, score
    texts = stats["texts"]["total"]
    report = {"schema": "EITS_PUBLIC_VIDEO_PROXY_1", "video": str(args.video), "frames_processed": index,
              "every_n_frames": args.every, "fps_source": fps, "seconds_covered": index * args.every / fps,
              "processing_seconds": elapsed, "weights": weights,
              "thresholds": {"vehicle": args.threshold, "head": args.head_threshold, "plate": args.plate_threshold},
              "counts": stats, "helmet_classes_of_heads": {"helmet": helmet[0], "no_helmet": helmet[1], "unverifiable": helmet[2]},
              "plate_found_per_vehicle_roi": (stats["plates"]["total"] / totals["vehicle_rois_for_plates"]
                                              if totals["vehicle_rois_for_plates"] else None),
              "ocr_vn_pattern_share": (stats["vn_pattern"]["total"] / texts) if texts else None,
              "suggested_demo_window": {"start_s": per_frame[best_start]["t"], "seconds": args.window,
                                        "median_vehicle_detections_per_sampled_frame": best_score},
              "activity_per_sampled_frame": [[round(r["t"], 2), r["vehicles"], r["motorcycles"], r["heads"]] for r in per_frame],
              "scope": "Unlabelled project video, sampled frames: proxy counts only, no accuracy; no image or plate "
                       "string stored; dev weights; closes no gate"}
    print(json.dumps({k: v for k, v in report.items() if k != "activity_per_sampled_frame"}, indent=1, sort_keys=True))
    args.out.write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")


if __name__ == "__main__":
    main()
