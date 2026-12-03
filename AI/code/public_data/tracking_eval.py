r"""Tracking evaluation: the same coarse detections through several software pipelines, with and without ground truth.

1. Labelled public video: HELMET Myanmar clips (every motorcycle boxed with its riders and a track id, 10 fps,
   1920x1080; test clips 34-39 and dev clips 31-32 of the public round are never trained on). Per-frame matching and the
   identity diagnostics come from the project's ``software.evaluation.tracking_metrics_v2.evaluate_tracking`` (greedy
   IoU >= 0.5 matching, id-switch and fragmentation diagnostics; NOT official IDF1/HOTA); MOTA is derived from its
   totals as 1 - (FN + FP + IDSW) / GT objects. Only tracks whose voted class is motorcycle are scored (the clips box
   motorcycles only).
2. Unlabelled project video: proxy diagnostics only (detection persistence between consecutive frames, class-flag
   flips, near-duplicates, track births and lifetimes); never an accuracy, never an image or a plate string.

The detector runs once per frame at a low score floor and its raw detections are cached (JSON outside the repository),
so every pipeline sees identical detections: differences between pipelines are software, what no pipeline can recover
is the model. The project holdout video (IMG_4150) is refused.

    .venv/bin/python -B -m software.public_data.tracking_eval detect-helmet --coarse <state> --clips 31,32,34-39 --out <dir>
    .venv/bin/python -B -m software.public_data.tracking_eval detect-video --coarse <state> --video <mov> --start 44 \
        --seconds 60 --out <dir>
    .venv/bin/python -B -m software.public_data.tracking_eval compare --detections <dir> --out <report.json>

The detect-* commands take ``--graph perception_coarse_dev_v2`` for weights of the Direction A coarse graph
(``coarse_graph_v2``) or ``--graph perception_coarse_dev_a90`` / ``perception_coarse_dev_a95`` for a PM1-budgeted one
(``coarse_graph_pm1``); the detection cache then records the graph id in its meta. Without it they read v1 weights, as
before.

They also take ``--box-encoding {linear,log}`` (Direction B/C weights: ``log``, ``coarse_box_b``). Without it the
encoding recorded next to ``--coarse`` (the run's summary.json or direction_b_options.json, or a qat_record.json) is used; a flag that contradicts the
record is refused, and a state with no record is read as ``linear`` with a warning (audit fix 07/11/2026). The meta of a
``log`` cache records ``box_encoding``, ``box_encoding_source`` and ``box_encoding_record``; a ``linear`` cache keeps the
meta it always had (no key = linear). ``compare`` and ``tune`` refuse a directory whose caches differ in weights
(``state_sha256``), graph or box encoding, and the report names the one detector in ``sources["detector"]``.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import copy
import csv
import hashlib
import json
from pathlib import Path
import statistics
import subprocess
from typing import Any, Iterable, Iterator

import numpy as np
from PIL import Image
import torch

from software.ml.model import FrameContext
from software.ml.traffic_tracker_v2 import TrackerError, TrafficTrackerV2

from .build_common import DATASETS_ROOT
from .coarse_graphs import COARSE_GRAPH_IDS, build_graph_model
from .coarse_box_b import BOX_ENCODINGS, check_encoding, resolve_box_encoding_cli
from .decode import decode_category, iou, nms, to_source
from .render import letterbox_geometry, render_coarse
from .train_public import load_state, resolve_graph

HELMET_ROOT = DATASETS_ROOT / "helmet_myanmar_osf"
HELMET_FPS = 10.0
MAX_TRACKS = 128

# Software pipelines compared on identical detections. "agnostic": the tracker associates every vehicle as one class
# and the class shown is the majority vote of the track's observations (the tracker itself only matches equal classes,
# so a flickering motorcycle flag otherwise breaks a track at every flip). "low": ByteTrack-style second threshold:
# a detection scoring in [low, high) may only continue a track confirmed in the previous frame that no strong detection
# covers (see ``TrackPipeline._select``); a track is never started or taken over from one. "min_observed": a track is output (drawn,
# counted) only after that many observations.
PIPELINES: dict[str, dict[str, Any]] = {
    "demo_first_render": {"high": 0.7, "low": None, "nms": 0.5, "agnostic": False, "max_gap": 0.5, "iou_min": 0.3,
                          "min_hits": 3, "min_observed": 3},
    "demo_tuned_render": {"high": 0.5, "low": None, "nms": 0.5, "agnostic": False, "max_gap": 1.0, "iou_min": 0.1,
                          "min_hits": 5, "min_observed": 5},
    "agnostic_vote": {"high": 0.5, "low": None, "nms": 0.5, "agnostic": True, "max_gap": 1.0, "iou_min": 0.1,
                      "min_hits": 5, "min_observed": 5},
    "agnostic_vote_byte": {"high": 0.5, "low": 0.2, "nms": 0.5, "agnostic": True, "max_gap": 1.0, "iou_min": 0.1,
                           "min_hits": 5, "min_observed": 5},
}


def refuse_holdout(video: Path) -> None:
    for text in (str(video), str(Path(video).resolve())):
        if "IMG_4150" in text.upper():
            raise SystemExit("IMG_4150 is the project holdout: refused")


def load_coarse(state: Path, device: torch.device, graph: str | None = None, box_encoding: str = "linear"):
    """Coarse model with the given weights; ``graph`` None is the v1 graph (the only one before Direction A).
    ``box_encoding`` (Direction B weights: "log"; the command line resolves it from the record next to the state) travels
    with the model to ``detect_frame``, which refuses a model without it."""
    model = build_graph_model(resolve_graph("perception_coarse", graph))
    load_state(model, state)
    model.coarse_box_encoding = check_encoding(box_encoding)
    return model.eval().to(device)


def detect_frame(model, pixels: np.ndarray, device: torch.device, floor: float, index: int) -> list[dict]:
    """Raw vehicle detections of one frame (score >= floor, NMS 0.7 only against exact duplicates), source pixels.
    ``model.coarse_box_encoding`` must say how the size channels of its weights are encoded (``load_coarse`` sets it): a
    model without it is refused instead of being decoded as linear (audit fix 07/11/2026)."""
    encoding = getattr(model, "coarse_box_encoding", None)
    if encoding is None:
        raise ValueError("model.coarse_box_encoding is not set: build the model with load_coarse(..., box_encoding=...) "
                         "(log-encoded weights decoded as linear give boxes a few pixels wide without any error)")
    box_encoding = check_encoding(encoding)
    height, width = pixels.shape[:2]
    geometry = letterbox_geometry(width, height)
    chw, _, _ = render_coarse(pixels)
    x = torch.from_numpy(chw.astype(np.float32) / np.float32(128))[None].to(device)
    with torch.no_grad():
        outputs = model(x, state=None, frame=FrameContext(epoch=f"f{index}", frame_id=0, pts_ns=0,
                                                         reset_reason="cold_each_frame_as_trained")).outputs
    found = []
    for det in decode_category(outputs, "vehicle", threshold=floor, nms_iou=0.7, box_encoding=box_encoding):
        box = to_source(det["bbox"], geometry, width, height)
        if box[2] - box[0] >= 4 and box[3] - box[1] >= 4:
            found.append({"bbox": [round(v, 2) for v in box], "score": round(float(det["score"]), 5),
                          "moto": round(float(det["motorcycle"]), 5)})
    return found


def helmet_frames(clip: int) -> Iterator[tuple[int, np.ndarray]]:
    directory = HELMET_ROOT / "part_7_extracted" / "part_7" / f"Yangon_II_{clip}"
    for path in sorted(directory.glob("*.jpg"), key=lambda p: int(p.stem)):
        with Image.open(path) as image:
            yield int(path.stem), np.asarray(image.convert("RGB"))


def helmet_ground_truth(clip: int) -> dict[int, list[dict]]:
    rows = defaultdict(list)
    with open(HELMET_ROOT / "annotation_extracted" / "annotation" / f"Yangon_II_{clip}.csv") as handle:
        for row in csv.DictReader(handle):
            x, y, w, h = (float(row[k]) for k in ("x", "y", "w", "h"))
            rows[int(row["frame_id"])].append({"gt_id": row["track_id"], "bbox": [x, y, x + w, y + h]})
    return rows


VNTRAFFIC_DIR = DATASETS_ROOT / "vn_vehicle_tracking" / "extracted" / "VNTraffic"
VNTRAFFIC_FPS = 30.0
VNTRAFFIC_MIN_ANNOTATED_HEIGHT = 25.0     # px at 1080p: smallest box of the VNTraffic ground truth
VNTRAFFIC_DEV_FRAMES = range(0, 250)      # software tuning half; the later half is the held-out test
VNTRAFFIC_TEST_FRAMES = range(250, 501)   # the ground truth stops at frame 500 (0-based, like the decoded video)


def vntraffic_ground_truth() -> dict[int, list[dict]]:
    """VNTraffic (Zenodo 18195750, CC BY 4.0): MOT rows frame,id,x,y,w,h (frames 0-500, 0-based), no class label.

    The archive also holds a JSON of 205 tracks; the MOT text file (85 ids) is the one named ground truth and is used.
    Two (frame, id) pairs occur twice with different boxes (ids 31 and 49); the second box keeps its place as a
    one-frame object of its own id, so the evaluator's one-id-per-frame rule holds and no box is dropped."""
    rows = defaultdict(list)
    with open(VNTRAFFIC_DIR / "VNTraffic_GroundTruth.txt") as handle:
        for line in handle:
            parts = line.strip().split(",")
            if len(parts) < 6:
                continue
            frame, track, x, y, w, h = int(parts[0]), parts[1], *(float(v) for v in parts[2:6])
            gt_id = f"vn{track}"
            if any(g["gt_id"] == gt_id for g in rows[frame]):
                gt_id = f"vn{track}_duplicate_f{frame}"
            rows[frame].append({"gt_id": gt_id, "bbox": [x, y, x + w, y + h]})
    return rows


def mot_scores_agnostic(frame_ids: list[int], gt: dict[int, list[dict]], outputs: list[list[dict]], fps: float,
                        min_height: float) -> dict:
    """Project evaluator, every vehicle as one class (the VNTraffic ground truth has no class)."""
    from software.evaluation.tracking_metrics_v2 import evaluate_tracking
    gt_frames, pred_frames = [], []
    for k, frame_id in enumerate(frame_ids):
        time_s = k / fps
        gt_frames.append({"frame_id": str(frame_id), "time_s": time_s,
                          "objects": [{"gt_id": g["gt_id"], "class_label": "vehicle", "bbox": g["bbox"]}
                                      for g in gt.get(frame_id, [])]})
        pred_frames.append({"frame_id": str(frame_id), "time_s": time_s,
                            "objects": [{"pred_id": f"t{o['track_id']}", "class_label": "vehicle", "bbox": o["bbox"]}
                                        for o in outputs[k] if o["observed"] and o["bbox"][3] - o["bbox"][1] >= min_height]})
    result = evaluate_tracking(gt_frames, pred_frames, iou_threshold=0.5, class_aware=True)
    totals = result["totals"]
    return {"gt_objects": sum(len(f["objects"]) for f in gt_frames),
            "gt_tracks": len({g["gt_id"] for f in gt_frames for g in f["objects"]}),
            "tp": totals["tp"], "fp": totals["fp"], "fn": totals["fn"],
            "id_switches": result["id_switch_diagnostic"], "fragmentation": result["fragmentation_diagnostic"]}


def vntraffic_scores(frames: list[dict], params: dict[str, Any], frame_height: float = 1080.0) -> dict:
    """Run one pipeline over the whole clip (tracks need their history), score the dev and test halves apart."""
    outputs, _ = run_pipeline(frames, VNTRAFFIC_FPS, params, frame_height=frame_height)
    gt = vntraffic_ground_truth()
    ids = [f["frame_id"] for f in frames]
    result = {}
    for name, span in (("dev_frames_0_249", VNTRAFFIC_DEV_FRAMES), ("test_frames_250_500", VNTRAFFIC_TEST_FRAMES)):
        keep = [k for k, fid in enumerate(ids) if fid in span]
        result[name] = summarise_mot({0: mot_scores_agnostic([ids[k] for k in keep], gt, [outputs[k] for k in keep],
                                                             VNTRAFFIC_FPS, VNTRAFFIC_MIN_ANNOTATED_HEIGHT)})
    return result


def video_frames(video: Path, start: float, seconds: float) -> Iterator[tuple[int, np.ndarray]]:
    refuse_holdout(video)
    probe = json.loads(subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                                "stream=width,height", "-of", "json", str(video)]))["streams"][0]
    width, height = int(probe["width"]), int(probe["height"])
    reader = subprocess.Popen(["ffmpeg", "-v", "error", "-noautorotate", "-ss", str(start), "-t", str(seconds), "-i",
                               str(video), "-f", "rawvideo", "-pix_fmt", "rgb24", "-"], stdout=subprocess.PIPE)
    index = 0
    while True:
        chunk = reader.stdout.read(width * height * 3)
        if len(chunk) < width * height * 3:
            break
        yield index, np.frombuffer(chunk, dtype=np.uint8).reshape(height, width, 3)
        index += 1
    reader.stdout.close()
    if reader.wait() != 0 or index == 0:
        raise SystemExit("ffmpeg failed or no frames")


WEAK_IOU = 0.3      # overlap that ties a low-score detection to a track (and marks it as a duplicate of a strong one)
MAX_FRAME_DETECTIONS = 64


class TrackPipeline:
    """One software pipeline on top of per-frame raw detections (see ``PIPELINES``)."""

    def __init__(self, params: dict[str, Any], fps: float | None = None) -> None:
        self.p = params
        # Counting gate: a shown track is counted once it has this many observed boxes. ``count_min_seconds`` (with the
        # source fps) raises it above ``min_observed``: short tracks of a weak detector are mostly fragments and false
        # boxes (02/11: counting at 3 observations gave 231 tracks for 66 vehicles on VNTraffic frames 0-249).
        if params.get("count_min_seconds") is not None and not fps:
            raise ValueError("count_min_seconds needs the source fps")
        seconds = params.get("count_min_seconds")
        self.count_min_observed = max(int(params["min_observed"]), int(round(seconds * fps)) if seconds is not None else 0)
        self.max_tracks = params.get("max_tracks", MAX_TRACKS)
        if type(self.max_tracks) is not int or not 1 <= self.max_tracks <= MAX_TRACKS:
            raise ValueError(f"max_tracks must be an integer within [1, {MAX_TRACKS}]")
        # max_detections stays at the tracker's limit: a frame offers at most MAX_FRAME_DETECTIONS boxes, and a smaller
        # track cap is handled by dropping births (see _update), never by refusing the frame.
        self.tracker = TrafficTrackerV2(max_tracks=self.max_tracks, max_detections=MAX_TRACKS, history_size=30,
                                        max_gap_s=params["max_gap"], min_hits=params["min_hits"],
                                        iou_min=params["iou_min"])
        self.previous_tracks: list[dict] = []
        self.moto_votes: dict[int, list[float]] = defaultdict(list)
        self.observed: Counter = Counter()
        self.counted: dict[int, str] = {}
        self.stats: Counter = Counter()

    def counting_rule(self) -> str:
        return (f"a track is counted once, by its voted class, when the tracker has confirmed it ({self.p['min_hits']} "
                f"hits) and it has at least {self.count_min_observed} observed boxes")

    def _select(self, raw: list[dict], frame_height: float | None) -> tuple[list[dict], list[dict], set[int]]:
        """Strong detections (score >= high, after NMS), the low-score detections offered to continue tracks, and the
        tracks they may continue.

        Eligible tracks were confirmed in the previous frame and are covered by no strong detection now (IoU < WEAK_IOU
        with every strong box). A detection scoring in [low, high) is offered if it overlaps an eligible track's last box
        (IoU >= WEAK_IOU) and no strong box (a partial duplicate of a strong box would otherwise steal the track while the
        strong box starts a new one); near-duplicates among them go through the same NMS as the strong boxes. Every
        candidate goes to the tracker, whose assignment against its predicted boxes
        picks the continuation; ``step`` then withdraws each low-score detection that would start a track or continue a
        track that is not eligible. A partial duplicate scoring at or above ``high`` is a strong box and still takes a
        track, exactly as with ``low`` off."""
        high, low = self.p["high"], self.p["low"]
        floor_px = self.p.get("min_height_frac", 0.0) * (frame_height or 0.0)
        if floor_px:
            raw = [d for d in raw if d["bbox"][3] - d["bbox"][1] >= floor_px]
        strong = nms([d for d in raw if d["score"] >= high], self.p["nms"])[:MAX_FRAME_DETECTIONS]
        weak: list[dict] = []
        eligible: set[int] = set()
        if low is not None:
            eligible = {t["track_id"] for t in self.previous_tracks
                        if t["confirmed"] and all(iou(t["bbox"], s["bbox"]) < WEAK_IOU for s in strong)}
            anchors = [t["bbox"] for t in self.previous_tracks if t["track_id"] in eligible]
            weak = nms([d for d in raw if low <= d["score"] < high
                        and all(iou(d["bbox"], s["bbox"]) < WEAK_IOU for s in strong)
                        and any(iou(d["bbox"], a) >= WEAK_IOU for a in anchors)],
                       self.p["nms"])[:max(0, MAX_FRAME_DETECTIONS - len(strong))]
        return strong, weak, eligible

    @staticmethod
    def _born(snapshot: dict) -> set[str]:
        """Detection ids the update turned into new tracks (an observed track with a one-entry history)."""
        return {t["history"][-1]["detection_id"] for t in snapshot["tracks"]
                if t["box_kind"] == "observed" and len(t["history"]) == 1}

    def _update(self, tracker: TrafficTrackerV2, payload: list[dict], frame_index: int,
                time_s: float) -> tuple[dict, list[dict]]:
        """One tracker update and the detections it took. At the track cap the detection dropped is the lowest-score one
        the tracker itself would start a track from, found on a copy of the tracker with the cap lifted: a detection that
        continues a track frees no slot. An unmatched detection takes no part in the assignment, so dropping the lowest
        scores among the planned births (the later one first on equal scores) frees exactly the slots needed; the plan is
        redone only if the update still refuses."""
        payload = list(payload)
        while True:
            try:
                return tracker.update(source_id="eval", epoch_id="sequence", frame_id=str(frame_index),
                                      timestamp_s=time_s, detections=payload), payload
            except TrackerError as error:
                if str(error) != "TRACK_CAP_EXCEEDED" or not payload:
                    raise
                planner = copy.deepcopy(tracker)
                planner._max_tracks = 1 << 30          # planning copy only: which detections would start a track?
                plan = planner.update(source_id="eval", epoch_id="sequence", frame_id=str(frame_index),
                                      timestamp_s=time_s, detections=payload)
                born = self._born(plan)
                births = [(k, p) for k, p in enumerate(payload) if p["detection_id"] in born] or list(enumerate(payload))
                excess = max(1, len(plan["tracks"]) - self.max_tracks)      # live + births above the cap
                victims = {k for k, _ in sorted(births, key=lambda kp: (kp[1]["score"], -kp[0]))[:excess]}
                payload = [p for k, p in enumerate(payload) if k not in victims]

    def step(self, raw: list[dict], frame_index: int, time_s: float, frame_height: float | None = None) -> list[dict]:
        strong, weak, eligible = self._select(raw, frame_height)
        by_id = {}
        payload = []
        for prefix, group in (("s", strong), ("w", weak)):
            for k, det in enumerate(group):
                det_id = f"{prefix}{k}"
                by_id[det_id] = det
                class_id = 0 if self.p["agnostic"] else (0 if det["moto"] >= 0.5 else 1)
                payload.append({"detection_id": det_id, "class_id": class_id, "bbox": det["bbox"],
                                "score": min(1.0, det["score"])})
        offered = len(payload)
        if weak:
            # A low-score detection may continue an eligible track and nothing else: the update is tried on a copy of the
            # tracker, and every low-score detection the tracker used to start a track or to continue a track that is
            # not eligible is withdrawn, until none is.
            while True:
                trial = copy.deepcopy(self.tracker)
                snapshot, used = self._update(trial, payload, frame_index, time_s)
                born = self._born(snapshot)
                withdraw = {t["history"][-1]["detection_id"] for t in snapshot["tracks"]
                            if t["box_kind"] == "observed" and t["history"][-1]["detection_id"].startswith("w")
                            and t["track_id"] not in eligible}
                if not withdraw:
                    break
                self.stats["low_score_births_refused"] += len(withdraw & born)
                self.stats["low_score_continuations_refused"] += len(withdraw - born)
                payload = [p for p in payload if p["detection_id"] not in withdraw]
            self.tracker = trial
        else:
            snapshot, used = self._update(self.tracker, payload, frame_index, time_s)
        dropped = {p["detection_id"] for p in payload} - {p["detection_id"] for p in used}
        # the cap only drops planned births, and a low-score birth would be refused anyway
        self.stats["low_score_births_refused"] += sum(1 for d in dropped if d.startswith("w"))
        self.stats["dropped_for_track_cap"] += sum(1 for d in dropped if not d.startswith("w"))
        self.stats["low_score_detections_kept"] += sum(1 for p in used if p["detection_id"].startswith("w"))
        self.stats["detections_offered"] += offered
        outputs = []
        for track in snapshot["tracks"]:
            observed = track["box_kind"] == "observed"
            if observed:
                det = by_id.get(track["history"][-1]["detection_id"]) if track["history"] else None
                if det is not None:
                    self.moto_votes[track["track_id"]].append(det["moto"])
                self.observed[track["track_id"]] += 1
            votes = self.moto_votes.get(track["track_id"])
            if self.p["agnostic"]:
                cut = self.p.get("moto_vote", 0.5)
                label = "motorcycle" if votes and statistics.fmean(votes) >= cut else "other_vehicle"
            else:
                label = "motorcycle" if track["class_id"] == 0 else "other_vehicle"
            if track["confirmed"] and self.observed[track["track_id"]] >= self.p["min_observed"]:
                if track["track_id"] not in self.counted and self.observed[track["track_id"]] >= self.count_min_observed:
                    self.counted[track["track_id"]] = label
                outputs.append({"track_id": track["track_id"], "class_label": label, "bbox": track["bbox"],
                                "observed": observed, "misses": track["misses"]})
        self.previous_tracks = snapshot["tracks"]
        self.stats["births"] = snapshot["counters"]["births"]
        return outputs

    def counts(self) -> dict[str, int]:
        return dict(Counter(self.counted.values()))


def run_pipeline(frames: list[dict], fps: float, params: dict[str, Any],
                 frame_height: float | None = None) -> tuple[list[list[dict]], dict]:
    pipeline = TrackPipeline(params, fps=fps)
    per_frame = [pipeline.step(frame["detections"], k, k / fps, frame_height) for k, frame in enumerate(frames)]
    lengths = [n for n in pipeline.observed.values()]
    output_tracks = {o["track_id"] for frame in per_frame for o in frame}
    stats = {"frames": len(frames), "births": pipeline.stats["births"],
             "births_per_minute": pipeline.stats["births"] / max(1e-9, len(frames) / fps / 60.0),
             "output_tracks": len(output_tracks), "counted_by_class": pipeline.counts(),
             "observed_frames_per_output_track": _quantiles([pipeline.observed[t] for t in output_tracks]),
             "observed_frames_per_track_all": _quantiles(lengths),
             "low_score_detections_kept": pipeline.stats["low_score_detections_kept"],
             "low_score_births_refused": pipeline.stats["low_score_births_refused"],
             "low_score_continuations_refused": pipeline.stats["low_score_continuations_refused"],
             "dropped_for_track_cap": pipeline.stats["dropped_for_track_cap"]}
    return per_frame, stats


def _quantiles(values: list[int]) -> dict | None:
    if not values:
        return None
    ordered = sorted(values)
    pick = lambda f: ordered[min(len(ordered) - 1, int(f * (len(ordered) - 1)))]
    return {"n": len(ordered), "p10": pick(0.1), "median": pick(0.5), "p90": pick(0.9), "max": ordered[-1]}


def detection_diagnostics(frames: list[dict], threshold: float, low: float = 0.2) -> dict:
    """Model-side behaviour between consecutive frames, independent of any tracker."""
    persist = persist_low = flips = pairs = dup = total = 0
    for current, following in zip(frames, frames[1:]):
        now = [d for d in current["detections"] if d["score"] >= threshold]
        nxt = [d for d in following["detections"] if d["score"] >= threshold]
        nxt_low = [d for d in following["detections"] if d["score"] >= low]
        total += len(now)
        for det in now:
            best = max(((iou(det["bbox"], o["bbox"]), o) for o in nxt), key=lambda pair: pair[0]) if nxt else (0.0, None)
            if best[0] >= 0.3:
                persist += 1
            elif any(iou(det["bbox"], o["bbox"]) >= 0.3 for o in nxt_low):
                persist_low += 1
            if best[0] >= 0.5:
                pairs += 1
                flips += (det["moto"] >= 0.5) != (best[1]["moto"] >= 0.5)
        for a in range(len(now)):
            for b in range(a + 1, len(now)):
                if 0.3 <= iou(now[a]["bbox"], now[b]["bbox"]) < 0.5:
                    dup += 1
    return {"threshold": threshold, "detections": total,
            "share_found_again_next_frame": persist / max(1, total),
            "share_found_next_frame_only_below_threshold": persist_low / max(1, total),
            "share_lost_next_frame": 1 - (persist + persist_low) / max(1, total),
            "class_flag_flip_rate_between_frames": flips / max(1, pairs),
            "near_duplicate_pairs_per_frame": dup / max(1, len(frames))}


HELMET_MIN_ANNOTATED_HEIGHT = 58.0   # px at 1080p: smallest motorcycle box in all Yangon_II annotations


def mot_scores(clip_frames: dict[int, list[dict]], gt: dict[int, list[dict]], outputs: list[list[dict]],
               fps: float, include_predicted: bool = False, min_height: float = HELMET_MIN_ANNOTATED_HEIGHT) -> dict:
    """Project evaluator on one clip: motorcycle tracks only, observed boxes (optionally coasting boxes too).
    Predictions lower than the smallest annotated motorcycle are not scored (the clips do not box smaller ones)."""
    from software.evaluation.tracking_metrics_v2 import evaluate_tracking
    frame_ids = sorted(clip_frames)
    gt_frames, pred_frames = [], []
    for k, frame_id in enumerate(frame_ids):
        time_s = k / fps
        gt_frames.append({"frame_id": str(frame_id), "time_s": time_s,
                          "objects": [{"gt_id": g["gt_id"], "class_label": "motorcycle", "bbox": g["bbox"]}
                                      for g in gt.get(frame_id, [])]})
        pred_frames.append({"frame_id": str(frame_id), "time_s": time_s,
                            "objects": [{"pred_id": f"t{o['track_id']}", "class_label": "motorcycle", "bbox": o["bbox"]}
                                        for o in outputs[k] if o["class_label"] == "motorcycle"
                                        and (o["observed"] or include_predicted)
                                        and o["bbox"][3] - o["bbox"][1] >= min_height]})
    result = evaluate_tracking(gt_frames, pred_frames, iou_threshold=0.5, class_aware=True)
    totals = result["totals"]
    gt_objects = sum(len(f["objects"]) for f in gt_frames)
    return {"gt_objects": gt_objects, "gt_tracks": len({g["gt_id"] for f in gt_frames for g in f["objects"]}),
            "tp": totals["tp"], "fp": totals["fp"], "fn": totals["fn"],
            "id_switches": result["id_switch_diagnostic"], "fragmentation": result["fragmentation_diagnostic"]}


def summarise_mot(per_clip: dict[int, dict]) -> dict:
    """Totals and derived rates; with no ground-truth object scored every rate is None (never a perfect 1.0)."""
    total = Counter()
    for scores in per_clip.values():
        total.update({k: v for k, v in scores.items()})
    gt = total["gt_objects"]
    return {"clips": sorted(per_clip), **dict(total),
            "mota": 1 - (total["fn"] + total["fp"] + total["id_switches"]) / gt if gt else None,
            "recall": total["tp"] / gt if gt else None,
            "precision": total["tp"] / max(1, total["tp"] + total["fp"]) if gt else None,
            "id_switches_per_gt_track": total["id_switches"] / total["gt_tracks"] if total["gt_tracks"] else None,
            "metric_status": "project evaluate_tracking diagnostics; MOTA derived; not official IDF1/HOTA"}


def save_detections(path: Path, frames: list[dict], meta: dict) -> None:
    if path.exists():
        raise SystemExit(f"{path} exists; detections are never overwritten")
    path.write_text(json.dumps({"meta": meta, "frames": frames}, separators=(",", ":")) + "\n")


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(path, "rb") as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


def _detect_all(model, frames: Iterable[tuple[int, np.ndarray]], device: torch.device, floor: float) -> tuple[list[dict], dict]:
    """Detections of every frame and the frame size (meta of a detection cache)."""
    out, size = [], {}
    for k, (fid, pixels) in enumerate(frames):
        size = size or {"width": int(pixels.shape[1]), "height": int(pixels.shape[0])}
        out.append({"frame_id": fid, "detections": detect_frame(model, pixels, device, floor, k)})
    return out, size


def _weights_meta(state: Path, floor: float, graph: str | None = None, box_encoding: str = "linear",
                  box_encoding_provenance: dict | None = None) -> dict:
    meta = {"state": str(state), "state_sha256": sha256_file(state), "floor": floor}
    if graph is not None:       # named only when asked for, so caches of the default graph keep their old meta
        meta["graph_id"] = resolve_graph("perception_coarse", graph)
    check_encoding(box_encoding)
    if box_encoding_provenance is not None and box_encoding_provenance["box_encoding"] != box_encoding:
        raise ValueError(f"the provenance names box encoding {box_encoding_provenance['box_encoding']!r}, "
                         f"the detection uses {box_encoding!r}")
    if box_encoding != "linear":   # likewise: Direction B weights only (no key = linear; linear caches keep their meta)
        meta["box_encoding"] = box_encoding
        if box_encoding_provenance is not None:       # where the encoding came from (audit fix 07/11/2026)
            meta["box_encoding_source"] = box_encoding_provenance["source"]
            meta["box_encoding_record"] = box_encoding_provenance["record"]
    elif box_encoding_provenance is not None and box_encoding_provenance["source"] == "default_no_record":
        # a linear decode that no record and no flag asked for is marked (not part of the detector identity); a linear
        # decode backed by a record or a flag keeps the old meta
        meta["box_encoding_source"] = "default_no_record"
    return meta


def cache_metas(detections: Path) -> dict[str, dict]:
    """The meta of every detection cache of a directory (``helmet_*.json``, ``vntraffic.json``, ``video.json``)."""
    names = sorted(path.name for path in detections.glob("helmet_*.json"))
    names += [name for name in ("vntraffic.json", "video.json") if (detections / name).exists()]
    return {name: json.loads((detections / name).read_text())["meta"] for name in names}


def detect_helmet(state: Path, clips: Iterable[int], out: Path, device: torch.device, floor: float,
                  graph: str | None = None, box_encoding: str = "linear", box_encoding_provenance: dict | None = None) -> None:
    model = load_coarse(state, device, graph, box_encoding)
    out.mkdir(parents=True, exist_ok=True)
    for clip in clips:
        frames, size = _detect_all(model, helmet_frames(clip), device, floor)
        save_detections(out / f"helmet_{clip}.json", frames,
                        {"clip": clip, "fps": HELMET_FPS, **size,
                         **_weights_meta(state, floor, graph, box_encoding, box_encoding_provenance)})


def detect_vntraffic(state: Path, out: Path, device: torch.device, floor: float, graph: str | None = None,
                     box_encoding: str = "linear", box_encoding_provenance: dict | None = None) -> None:
    model = load_coarse(state, device, graph, box_encoding)
    out.mkdir(parents=True, exist_ok=True)
    frames, size = _detect_all(model, video_frames(VNTRAFFIC_DIR / "VNTraffic_Original-video.mp4", 0.0, 3600.0),
                               device, floor)
    save_detections(out / "vntraffic.json", frames, {"source": "VNTraffic (Zenodo 18195750, CC BY 4.0)",
                                                    "fps": VNTRAFFIC_FPS, **size,
                                                    **_weights_meta(state, floor, graph, box_encoding,
                                                                    box_encoding_provenance)})


def detect_video(state: Path, video: Path, start: float, seconds: float, out: Path, device: torch.device,
                 floor: float, graph: str | None = None, box_encoding: str = "linear",
                 box_encoding_provenance: dict | None = None) -> None:
    model = load_coarse(state, device, graph, box_encoding)
    fps_text = subprocess.check_output(["ffprobe", "-v", "error", "-select_streams", "v:0", "-show_entries",
                                        "stream=r_frame_rate", "-of", "default=nw=1:nk=1", str(video)]).decode().strip()
    num, den = (int(v) for v in fps_text.split("/"))
    out.mkdir(parents=True, exist_ok=True)
    frames, size = _detect_all(model, video_frames(video, start, seconds), device, floor)
    save_detections(out / "video.json", frames, {"video": str(video), "start_s": start, "seconds": seconds,
                                                  "fps": num / den, **size,
                                                  **_weights_meta(state, floor, graph, box_encoding, box_encoding_provenance)})


def check_floor(meta: dict, pipelines: dict[str, dict[str, Any]], source: str) -> None:
    """Refuse a pipeline whose score thresholds lie below the floor the detections were cached at: the cache holds no
    detection under the floor, so such a threshold would be scored on data the real decoder would not produce."""
    floor = float(meta.get("floor") or 0.0)
    for name, params in pipelines.items():
        for key in ("high", "low"):
            value = params.get(key)
            if value is not None and value < floor:
                raise SystemExit(f"pipeline {name!r}: {key} {value} is below the detection floor {floor} of {source}")


def _frame_height(meta: dict, pipelines: dict[str, dict[str, Any]], source: str, default: float | None) -> float | None:
    """Frame height of a cache (for ``min_height_frac``); caches made before 02/11 store none."""
    if meta.get("height"):
        return float(meta["height"])
    if default is None and any(params.get("min_height_frac") for params in pipelines.values()):
        raise SystemExit(f"{source} records no frame height (made before 02/11): re-run its detect command")
    return default


def detector_identity(meta: dict) -> dict:
    """What produced a detection cache: the weights (``state_sha256``), the graph and the box encoding. A cache made
    before an option existed names no graph (the v1 graph) and no encoding (linear), and an oracle cache names no
    weights at all (audit fix 07/11/2026)."""
    has_weights = "state_sha256" in meta
    return {"state_sha256": meta.get("state_sha256"),
            "graph_id": meta.get("graph_id") or (resolve_graph("perception_coarse", None) if has_weights else None),
            "box_encoding": meta.get("box_encoding", "linear")}


def check_same_detector(metas: dict[str, dict]) -> dict | None:
    """Refuse detection caches that were not made by one detector and return that detector's identity (None without
    caches). A pipeline comparison or a tuning run over caches of different weights, graphs or box encodings would score
    a mixture of detectors under one name; ``metas`` maps each cache's file name to its meta (audit fix 07/11/2026)."""
    groups: dict[tuple, list[str]] = defaultdict(list)
    identities: dict[tuple, dict] = {}
    for source, meta in metas.items():
        identity = detector_identity(meta)
        key = tuple(sorted(identity.items(), key=lambda item: item[0]))
        groups[key].append(source)
        identities[key] = identity
    if len(groups) > 1:
        lines = "; ".join(f"{', '.join(sorted(sources))}: state_sha256 {str(identities[key]['state_sha256'])[:12]}, graph "
                          f"{identities[key]['graph_id']}, box_encoding {identities[key]['box_encoding']}"
                          for key, sources in groups.items())
        raise SystemExit("the detection caches come from different detectors (weights, graph or box encoding differ): "
                         f"{lines}. Run every detect command with the same --coarse, --graph and --box-encoding into one "
                         "directory, and keep other detectors in their own")
    return next(iter(identities.values()), None)


def oracle_detections(out: Path, drop: float, jitter: float, fp_per_frame: float, seed: int,
                      clips: Iterable[int] = (31, 32, 34, 35, 36, 37, 38, 39)) -> None:
    """Detections made from the ground truth (software ceiling of the tracking pipelines, no detector involved).

    Each true box is kept with probability 1 - ``drop``, its centre moved by N(0, ``jitter``) box sizes and its width
    and height scaled by exp(N(0, ``jitter``)); Poisson(``fp_per_frame``) false boxes per frame take the size of a random
    true box at a uniform position. Scores: true 0.9 +- 0.05, false U(0.5, 0.8); motorcycle probability 0.9 on HELMET
    (every boxed object is a motorcycle), 0.5 on VNTraffic (no class)."""
    rng = np.random.default_rng(seed)
    out.mkdir(parents=True, exist_ok=True)

    def frame(boxes: list[list[float]], width: float, height: float, moto: float) -> list[dict]:
        dets = []
        for x1, y1, x2, y2 in boxes:
            if rng.random() < drop:
                continue
            w, h = x2 - x1, y2 - y1
            cx, cy = (x1 + x2) / 2 + rng.normal(0, jitter) * w, (y1 + y2) / 2 + rng.normal(0, jitter) * h
            w, h = w * float(np.exp(rng.normal(0, jitter))), h * float(np.exp(rng.normal(0, jitter)))
            dets.append({"bbox": [cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2],
                         "score": float(np.clip(0.9 + rng.normal(0, 0.05), 0.5, 1.0)), "moto": moto})
        for _ in range(rng.poisson(fp_per_frame) if boxes else 0):
            x1, y1, x2, y2 = boxes[int(rng.integers(len(boxes)))]
            w, h = x2 - x1, y2 - y1
            cx, cy = rng.uniform(w / 2, width - w / 2), rng.uniform(h / 2, height - h / 2)
            dets.append({"bbox": [cx - w / 2, cy - h / 2, cx + w / 2, cy + h / 2],
                         "score": float(rng.uniform(0.5, 0.8)), "moto": 0.5})
        return dets
    meta = {"oracle": {"drop": drop, "jitter": jitter, "fp_per_frame": fp_per_frame, "seed": seed}}
    for clip in clips:
        directory = HELMET_ROOT / "part_7_extracted" / "part_7" / f"Yangon_II_{clip}"
        frame_ids = sorted(int(path.stem) for path in directory.glob("*.jpg"))
        gt = helmet_ground_truth(clip)
        frames = [{"frame_id": fid, "detections": frame([g["bbox"] for g in gt.get(fid, [])], 1920.0, 1080.0, 0.9)}
                  for fid in frame_ids]
        save_detections(out / f"helmet_{clip}.json", frames, {"clip": clip, "fps": HELMET_FPS, **meta})
    gt = vntraffic_ground_truth()
    frames = [{"frame_id": k, "detections": frame([g["bbox"] for g in gt.get(k, [])], 1920.0, 1080.0, 0.5)}
              for k in range(510)]
    save_detections(out / "vntraffic.json", frames, {"fps": VNTRAFFIC_FPS, **meta})


def compare(detections: Path, pipelines: dict[str, dict[str, Any]]) -> dict:
    """Every pipeline on the cached detections of one directory. The report keeps each cache's meta (weights path and
    SHA-256, floor, fps, frame size) and refuses pipelines whose thresholds lie below a cache's floor; a clip set with
    nothing to score reports None rates. The caches must all come from one detector (weights, graph, box encoding:
    ``check_same_detector``), which ``sources["detector"]`` names."""
    report: dict[str, Any] = {"schema": "EITS_PUBLIC_TRACKING_COMPARISON_2", "pipelines": pipelines, "helmet": {},
                              "video": None, "sources": {"detections_dir": str(detections), "helmet": {}}}
    clips = sorted(int(p.stem.split("_")[1]) for p in detections.glob("helmet_*.json"))
    helmet = {clip: json.loads((detections / f"helmet_{clip}.json").read_text()) for clip in clips}
    vn = detections / "vntraffic.json"
    vn_data = json.loads(vn.read_text()) if vn.exists() else None
    video = detections / "video.json"
    video_data = json.loads(video.read_text()) if video.exists() else None
    report["sources"]["detector"] = check_same_detector({
        **{f"helmet_{clip}.json": data["meta"] for clip, data in helmet.items()},
        **({} if vn_data is None else {"vntraffic.json": vn_data["meta"]}),
        **({} if video_data is None else {"video.json": video_data["meta"]})})
    for clip, data in helmet.items():
        check_floor(data["meta"], pipelines, f"helmet_{clip}.json")
        report["sources"]["helmet"][str(clip)] = data["meta"]
    for name, params in pipelines.items():
        per_clip, per_clip_coast = {}, {}
        for clip, data in helmet.items():
            frames, fps = data["frames"], data["meta"]["fps"]
            gt = helmet_ground_truth(clip)
            outputs, _ = run_pipeline(frames, fps, params,
                                      frame_height=_frame_height(data["meta"], pipelines, f"helmet_{clip}.json", 1080.0))
            frame_map = {f["frame_id"]: f for f in frames}
            per_clip[clip] = mot_scores(frame_map, gt, outputs, fps)
            per_clip_coast[clip] = mot_scores(frame_map, gt, outputs, fps, include_predicted=True)
        report["helmet"][name] = {
            "test_clips_34_39": summarise_mot({c: s for c, s in per_clip.items() if 34 <= c <= 39}),
            "dev_clips_31_32": summarise_mot({c: s for c, s in per_clip.items() if c in (31, 32)}),
            "test_clips_with_coasting_boxes": summarise_mot({c: s for c, s in per_clip_coast.items() if 34 <= c <= 39})}
    if vn_data is not None:
        data = vn_data
        check_floor(data["meta"], pipelines, "vntraffic.json")
        report["sources"]["vntraffic"] = data["meta"]
        height = _frame_height(data["meta"], pipelines, "vntraffic.json", 1080.0)
        report["vntraffic"] = {name: vntraffic_scores(data["frames"], params, height) for name, params in pipelines.items()}
    if video_data is not None:
        data = video_data
        check_floor(data["meta"], pipelines, "video.json")
        frames, fps = data["frames"], data["meta"]["fps"]
        height = _frame_height(data["meta"], pipelines, "video.json", None)
        report["sources"]["video"] = data["meta"]
        report["video"] = {"meta": data["meta"],
                           "detection_diagnostics": {str(t): detection_diagnostics(frames, t) for t in (0.5, 0.7)},
                           "pipelines": {name: run_pipeline(frames, fps, params, frame_height=height)[1]
                                         for name, params in pipelines.items()}}
    if clips:
        report["helmet_detection_diagnostics"] = {
            str(t): detection_diagnostics([f for clip, data in helmet.items() if 34 <= clip <= 39
                                           for f in data["frames"]], t)
            for t in (0.5, 0.7)}
    report["scope"] = ("HELMET test clips: project tracking diagnostics against public ground truth (motorcycles only); "
                       "project video: proxy counts only; closes no gate")
    return report


def tune(detections: Path, grid: dict[str, list], dev_clips: tuple[int, ...] = (31, 32), vntraffic: bool = False) -> dict:
    """Grid search of pipeline parameters on the dev clips only (MOTA of motorcycle tracks); the test clips are
    measured once with the winner. With ``vntraffic`` the objective is the mean of that MOTA and the class-agnostic MOTA
    of VNTraffic frames 0-249 (the dev half; the pipeline runs over the whole clip, frames 250-500 are not scored here).
    Grid thresholds below a cache's floor are refused (see ``check_floor``). Returns the ranking (top 10) and the chosen
    parameters. Every cache of the directory, not only the ones read, must come from one detector
    (``check_same_detector``), as in ``compare``: the parameters tuned here are applied to the test caches beside them."""
    import itertools
    data = {clip: json.loads((detections / f"helmet_{clip}.json").read_text()) for clip in dev_clips}
    vn_data = json.loads((detections / "vntraffic.json").read_text()) if vntraffic else None
    detector = check_same_detector(cache_metas(detections))
    truth = {clip: helmet_ground_truth(clip) for clip in dev_clips}
    bounds = {"grid": {key: min((v for v in grid.get(key, []) if v is not None), default=None) for key in ("high", "low")}}
    for clip in dev_clips:
        check_floor(data[clip]["meta"], bounds, f"helmet_{clip}.json")
    if vn_data is not None:
        check_floor(vn_data["meta"], bounds, "vntraffic.json")
    keys = sorted(grid)
    ranking = []
    for values in itertools.product(*(grid[k] for k in keys)):
        params = dict(zip(keys, values))
        if params.get("low") is not None and params["low"] >= params["high"]:
            continue
        per_clip = {}
        for clip in dev_clips:
            frames = data[clip]["frames"]
            height = _frame_height(data[clip]["meta"], {"p": params}, f"helmet_{clip}.json", 1080.0)
            outputs, _ = run_pipeline(frames, HELMET_FPS, params, frame_height=height)
            per_clip[clip] = mot_scores({f["frame_id"]: f for f in frames}, truth[clip], outputs, HELMET_FPS)
        summary = summarise_mot(per_clip)
        objective, switches = summary["mota"], summary["id_switches"]
        if objective is None:
            raise SystemExit("the dev clips hold no ground-truth object to score")
        if vn_data is not None:
            height = _frame_height(vn_data["meta"], {"p": params}, "vntraffic.json", 1080.0)
            vn = vntraffic_scores(vn_data["frames"], params, height)["dev_frames_0_249"]
            summary = {"helmet_dev_clips": summary, "vntraffic_dev_frames_0_249": vn}
            objective, switches = (objective + vn["mota"]) / 2, switches + vn["id_switches"]
        ranking.append((objective, -switches, params, summary))
    ranking.sort(key=lambda item: (item[0], item[1]), reverse=True)
    return {"dev_clips": list(dev_clips), "vntraffic_dev": vntraffic, "grid": grid, "evaluated": len(ranking),
            "objective": "mean of HELMET dev MOTA and VNTraffic dev MOTA" if vntraffic else "HELMET dev MOTA",
            "sources": {"detections_dir": str(detections), "helmet": {str(c): data[c]["meta"] for c in dev_clips},
                        "vntraffic": None if vn_data is None else vn_data["meta"], "detector": detector},
            "top": [{"params": p, "objective": o, "dev": s} for o, _, p, s in ranking[:10]], "chosen": ranking[0][2]}


def parse_clips(text: str) -> list[int]:
    clips = []
    for part in text.split(","):
        if "-" in part:
            a, b = (int(v) for v in part.split("-"))
            clips.extend(range(a, b + 1))
        else:
            clips.append(int(part))
    return clips


BOX_ENCODING_HELP = ("size channels of the --coarse weights: linear or Direction B/C log (default: the encoding recorded "
                     "next to --coarse, else linear with a warning); a value that contradicts the record is refused")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="command", required=True)
    helmet = sub.add_parser("detect-helmet")
    helmet.add_argument("--coarse", type=Path, required=True)
    helmet.add_argument("--graph", choices=COARSE_GRAPH_IDS, help="graph of the --coarse weights (default: v1)")
    helmet.add_argument("--clips", default="31,32,34-39")
    helmet.add_argument("--box-encoding", choices=BOX_ENCODINGS, default=None, help=BOX_ENCODING_HELP)
    helmet.add_argument("--floor", type=float, default=0.1)
    helmet.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    helmet.add_argument("--out", type=Path, required=True)
    video = sub.add_parser("detect-video")
    video.add_argument("--coarse", type=Path, required=True)
    video.add_argument("--graph", choices=COARSE_GRAPH_IDS, help="graph of the --coarse weights (default: v1)")
    video.add_argument("--video", type=Path, required=True)
    video.add_argument("--box-encoding", choices=BOX_ENCODINGS, default=None, help=BOX_ENCODING_HELP)
    video.add_argument("--start", type=float, default=0.0)
    video.add_argument("--seconds", type=float, default=60.0)
    video.add_argument("--floor", type=float, default=0.1)
    video.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    video.add_argument("--out", type=Path, required=True)
    tun = sub.add_parser("tune")
    tun.add_argument("--detections", type=Path, required=True)
    tun.add_argument("--grid", type=Path, required=True, help="JSON {param: [values]}")
    tun.add_argument("--out", type=Path, required=True)
    tun.add_argument("--vntraffic", action="store_true", help="add VNTraffic frames 0-249 to the objective")
    vnd = sub.add_parser("detect-vntraffic")
    vnd.add_argument("--coarse", type=Path, required=True)
    vnd.add_argument("--graph", choices=COARSE_GRAPH_IDS, help="graph of the --coarse weights (default: v1)")
    vnd.add_argument("--floor", type=float, default=0.1)
    vnd.add_argument("--box-encoding", choices=BOX_ENCODINGS, default=None, help=BOX_ENCODING_HELP)
    vnd.add_argument("--device", default="mps" if torch.backends.mps.is_available() else "cpu")
    vnd.add_argument("--out", type=Path, required=True)
    orc = sub.add_parser("oracle", help="detections from the ground truth (tracking-software ceiling)")
    orc.add_argument("--drop", type=float, default=0.0)
    orc.add_argument("--jitter", type=float, default=0.0)
    orc.add_argument("--fp-per-frame", type=float, default=0.0)
    orc.add_argument("--seed", type=int, default=0)
    orc.add_argument("--out", type=Path, required=True)
    comp = sub.add_parser("compare")
    comp.add_argument("--detections", type=Path, required=True)
    comp.add_argument("--pipelines", type=Path, help="JSON of pipelines (default: the built-in set)")
    comp.add_argument("--out", type=Path, required=True)
    args = parser.parse_args()
    if args.command == "detect-helmet":
        box_encoding, provenance = resolve_box_encoding_cli(args.coarse, args.box_encoding, error=parser.error)
        detect_helmet(args.coarse, parse_clips(args.clips), args.out, torch.device(args.device), args.floor, args.graph,
                      box_encoding=box_encoding, box_encoding_provenance=provenance)
    elif args.command == "detect-video":
        refuse_holdout(args.video)
        box_encoding, provenance = resolve_box_encoding_cli(args.coarse, args.box_encoding, error=parser.error)
        detect_video(args.coarse, args.video, args.start, args.seconds, args.out, torch.device(args.device), args.floor,
                     args.graph, box_encoding=box_encoding, box_encoding_provenance=provenance)
    elif args.command == "oracle":
        oracle_detections(args.out, args.drop, args.jitter, args.fp_per_frame, args.seed)
    elif args.command == "detect-vntraffic":
        box_encoding, provenance = resolve_box_encoding_cli(args.coarse, args.box_encoding, error=parser.error)
        detect_vntraffic(args.coarse, args.out, torch.device(args.device), args.floor, args.graph,
                         box_encoding=box_encoding, box_encoding_provenance=provenance)
    elif args.command == "tune":
        if args.out.exists() or not args.out.parent.is_dir():
            raise SystemExit("--out exists or its directory is missing")
        report = tune(args.detections, json.loads(args.grid.read_text()), vntraffic=args.vntraffic)
        print(json.dumps({"chosen": report["chosen"], "best_dev": report["top"][0]["dev"]}, indent=1))
        args.out.write_text(json.dumps(report, indent=1, sort_keys=True) + "\n")
    else:
        if args.out.exists() or not args.out.parent.is_dir():
            raise SystemExit("--out exists or its directory is missing")
        pipelines = json.loads(args.pipelines.read_text()) if args.pipelines else PIPELINES
        report = compare(args.detections, pipelines)
        text = json.dumps(report, indent=1, sort_keys=True)
        print(json.dumps({k: v for k, v in report.items() if k != "pipelines"}, indent=1, sort_keys=True)[:20000])
        args.out.write_text(text + "\n")


if __name__ == "__main__":
    main()
