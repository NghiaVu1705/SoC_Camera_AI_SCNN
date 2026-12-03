"""NumPy-only HOST diagnostic tracking, not an ID-quality or board claim.

Class-aware greedy association consumes detector-selected XYXY boxes in the
caller's coordinate space. Global IoU order is descending, then track ID,
then detection index. Scores never override class/IoU gates. Each track's
center velocity comes from its two most recent matched observations, using
their actual timestamps; prediction translates the last observed box without
changing its size. Missing observations may be predicted for at most 0.3 s.

Three matched observations confirm a track (not necessarily consecutive).
Prediction is never a new observation. Histories contain only observed
centroids and are bounded to 30 entries. These are diagnostic heuristics;
same-class crossings, occlusion, or poor detections can still change IDs.
No images, model execution, training, ground truth, scipy or cv2 are used.
"""
from __future__ import annotations

from collections import deque
from dataclasses import dataclass
import math
from numbers import Real

import numpy as np


@dataclass
class _Track:
    track_id: int
    label: int
    observed_box: np.ndarray
    score: float
    born: float
    last_seen: float
    velocity: np.ndarray
    history: deque
    hits: int = 1
    opportunities: int = 1
    confirmed: bool = False


def _finite_real(value, name: str) -> float:
    if isinstance(value, (bool, np.bool_)) or not isinstance(value, Real):
        raise ValueError(name + " must be a finite real number")
    value = float(value)
    if not math.isfinite(value):
        raise ValueError(name + " must be a finite real number")
    return value


def _validate_geometry(boxes: np.ndarray) -> None:
    with np.errstate(over="ignore", invalid="ignore"):
        dimensions = boxes[:, 2:] - boxes[:, :2]
        areas = dimensions[:, 0] * dimensions[:, 1]
    if (not np.isfinite(boxes).all() or not np.isfinite(dimensions).all()
            or not np.isfinite(areas).all() or (dimensions <= 0).any() or (areas <= 0).any()):
        raise ValueError("Boxes require finite XYXY coordinates and positive finite area")


def _center(box: np.ndarray) -> np.ndarray:
    return box[:2] / 2 + box[2:] / 2


def _iou_matrix(a: np.ndarray, b: np.ndarray) -> np.ndarray:
    """Vectorized pairwise IoU for already-validated finite positive boxes."""
    # Normalize areas before adding them to avoid overflowing a finite union.
    with np.errstate(over="ignore", invalid="ignore"):
        intersection_wh = np.maximum(0.0, np.minimum(a[:, None, 2:], b[None, :, 2:])
                                     - np.maximum(a[:, None, :2], b[None, :, :2]))
        intersection = intersection_wh[:, :, 0] * intersection_wh[:, :, 1]
    area_a = np.prod(a[:, 2:] - a[:, :2], axis=1)[:, None]
    area_b = np.prod(b[:, 2:] - b[:, :2], axis=1)[None, :]
    scale = np.maximum(area_a, area_b)
    overlap = intersection / scale
    return overlap / (area_a / scale + area_b / scale - overlap)


class TinyCNNVideoTracker:
    """Bounded-gap tracker with monotonic IDs and an explicit timeline reset."""

    def __init__(self, iou_threshold: float = 0.3, max_gap_seconds: float = 0.3,
                 min_hits: int = 3, history_size: int = 30) -> None:
        self.iou_threshold = _finite_real(iou_threshold, "iou_threshold")
        self.max_gap_seconds = _finite_real(max_gap_seconds, "max_gap_seconds")
        if not 0 < self.iou_threshold <= 1:
            raise ValueError("iou_threshold must be in (0,1]")
        if not 0 < self.max_gap_seconds <= 0.3:
            raise ValueError("max_gap_seconds must be in (0,0.3]")
        if isinstance(min_hits, bool) or not isinstance(min_hits, int) or min_hits < 3:
            raise ValueError("min_hits must be an integer of at least 3 observations")
        if isinstance(history_size, bool) or not isinstance(history_size, int) or not 1 <= history_size <= 30:
            raise ValueError("history_size must be an integer in [1,30]")
        self.min_hits, self.history_size = min_hits, history_size
        self._tracks: dict[int, _Track] = {}
        self._ended: deque = deque(maxlen=200)
        self._deaths = 0
        self._ended_opportunities = 0
        self._retired_stats = {name: {"count": 0, "sum": 0.0, "min": None, "max": None}
                               for name in ("lifetime_seconds", "observed_span_seconds", "hit_ratio")}
        self._next_id = 1
        self._last_timestamp: float | None = None
        self._frames = 0
        self._confirmed_total = 0
        self._observations = 0
        self._predicted_outputs = 0
        self._resets = 0

    def _inputs(self, boxes, scores, labels, timestamp):
        timestamp = _finite_real(timestamp, "timestamp")
        if timestamp < 0 or (self._last_timestamp is not None and timestamp <= self._last_timestamp):
            raise ValueError("Timestamps must be nonnegative and strictly increasing; reset for a new timeline")
        boxes, scores, labels = np.asarray(boxes), np.asarray(scores), np.asarray(labels)
        if boxes.shape == (0,):
            boxes = boxes.reshape(0, 4)
        if boxes.ndim != 2 or boxes.shape[1] != 4 or boxes.dtype.kind not in "fiu":
            raise ValueError("boxes must have numeric shape [N,4]")
        count = boxes.shape[0]
        if scores.shape != (count,) or scores.dtype.kind not in "fiu":
            raise ValueError("scores must have numeric shape [N]")
        if labels.shape != (count,) or (count and labels.dtype.kind not in "iu"):
            raise ValueError("labels must have integer shape [N]")
        if count and ((labels < 0).any() or (labels > np.iinfo(np.int64).max).any()):
            raise ValueError("labels must be nonnegative signed-64-representable class IDs")
        boxes = boxes.astype(np.float64, copy=True)
        scores = scores.astype(np.float64, copy=True)
        labels = labels.astype(np.int64, copy=True)
        _validate_geometry(boxes)
        if not np.isfinite(scores).all() or (scores < 0).any() or (scores > 1).any():
            raise ValueError("scores must be finite probabilities in [0,1]")
        return boxes, scores, labels, timestamp

    def update(self, boxes, scores, labels, timestamp) -> list[dict]:
        """Associate one frame; invalid input leaves all tracker state unchanged.

        Output box is observed if matched=True, otherwise a bounded prediction.
        observed_box/score always describe the last matched detection. History
        is a list of observed {timestamp,x,y} centroids.
        Empty detections advance time and may retire tracks. Expiration occurs
        before association, so a detection after the gap creates a new ID.
        """
        boxes, scores, labels, timestamp = self._inputs(boxes, scores, labels, timestamp)
        expired, predictions = [], {}
        for track_id, track in self._tracks.items():
            missing = timestamp - track.last_seen
            if missing > self.max_gap_seconds:
                expired.append(track_id)
                continue
            with np.errstate(over="ignore", invalid="ignore"):
                offset = track.velocity * missing
                predicted = track.observed_box + np.tile(offset, 2)
            _validate_geometry(predicted[None])
            predictions[track_id] = predicted
        matched, used = {}, set()
        if predictions and len(boxes):
            track_ids = np.array(sorted(predictions), dtype=np.int64)
            track_labels = np.array([self._tracks[int(track_id)].label for track_id in track_ids], dtype=np.int64)
            predicted_boxes = np.stack([predictions[int(track_id)] for track_id in track_ids])
            overlaps = _iou_matrix(predicted_boxes, boxes)
            rows, columns = np.nonzero((overlaps >= self.iou_threshold)
                                       & (track_labels[:, None] == labels[None, :]))
            order = np.lexsort((columns, track_ids[rows], -overlaps[rows, columns]))
            for candidate in order:
                track_id, index = int(track_ids[rows[candidate]]), int(columns[candidate])
                if track_id not in matched and index not in used:
                    matched[track_id] = index
                    used.add(index)
        # Validate every proposed velocity before any mutation/retirement.
        velocities = {}
        for track_id, index in matched.items():
            track = self._tracks[track_id]
            with np.errstate(over="ignore", invalid="ignore", divide="ignore"):
                velocity = (_center(boxes[index]) - _center(track.observed_box)) / (timestamp - track.last_seen)
            if not np.isfinite(velocity).all():
                raise ValueError("Timestamp/coordinate difference produces nonfinite velocity")
            velocities[track_id] = velocity

        for track_id in expired:
            track = self._tracks.pop(track_id)
            self._retire(track, track.last_seen + self.max_gap_seconds, "expired")
        for track_id in predictions:
            track = self._tracks[track_id]
            track.opportunities += 1
            if track_id in matched:
                index = matched[track_id]
                track.velocity = velocities[track_id]
                track.observed_box = boxes[index].copy()
                track.score, track.last_seen = float(scores[index]), timestamp
                track.hits += 1
                track.history.append((timestamp, _center(boxes[index]).tolist()))
                if not track.confirmed and track.hits >= self.min_hits:
                    track.confirmed = True
                    self._confirmed_total += 1
            else:
                self._predicted_outputs += 1
        born = set()
        for index in range(len(boxes)):
            if index in used:
                continue
            track_id = self._next_id
            self._next_id += 1
            track = _Track(track_id, int(labels[index]), boxes[index].copy(), float(scores[index]),
                           timestamp, timestamp, np.zeros(2, dtype=np.float64),
                           deque([(timestamp, _center(boxes[index]).tolist())], maxlen=self.history_size))
            self._tracks[track_id] = track
            born.add(track_id)
        self._frames += 1
        self._observations += len(boxes)
        self._last_timestamp = timestamp
        result = []
        for track_id, track in sorted(self._tracks.items()):
            observed = track_id in matched or track_id in born
            box = track.observed_box if observed else predictions[track_id]
            result.append({"track_id": track_id, "label": track.label, "box": box.tolist(),
                           "score": track.score, "matched": observed, "confirmed": track.confirmed,
                           "hits": track.hits, "age_seconds": timestamp - track.born,
                           "miss_seconds": timestamp - track.last_seen,
                           "box_kind": "observed" if observed else "predicted",
                           "observed_box": track.observed_box.tolist(),
                           "last_observed_timestamp": track.last_seen,
                           "score_kind": "last_observed_detection",
                           "history": [{"timestamp": time, "x": center[0], "y": center[1]}
                                       for time, center in track.history],
                           "history_kind": "observed_centroids"})
        return result

    @staticmethod
    def _lifetime(track: _Track, time: float, status: str) -> dict:
        return {"track_id": track.track_id, "label": track.label, "status": status,
                "born_timestamp": track.born, "last_observed_timestamp": track.last_seen,
                "ended_timestamp": None if status == "active" else time,
                "lifetime_seconds": time - track.born,
                "observed_span_seconds": track.last_seen - track.born,
                "hits": track.hits, "update_opportunities": track.opportunities,
                "hit_ratio": track.hits / track.opportunities, "confirmed": track.confirmed}

    def _retire(self, track: _Track, time: float, status: str) -> None:
        record = self._lifetime(track, time, status)
        self._ended.append(record)
        self._deaths += 1
        self._ended_opportunities += track.opportunities
        for name, stats in self._retired_stats.items():
            value = record[name]
            stats["count"] += 1
            stats["sum"] += value
            stats["min"] = value if stats["min"] is None else min(stats["min"], value)
            stats["max"] = value if stats["max"] is None else max(stats["max"], value)

    def summary(self, max_lifetimes: int = 200) -> dict:
        """Lifecycle statistics, not IDsW/MOTA or any ground-truth quality metric.

        Hit ratio = matched observations / updates while alive within gap.
        The first update after expiry is not an opportunity. Expired lifetime
        ends at last observation + gap; reset lifetime ends at the last update.
        Counts are cumulative across reset(); only the active timeline resets.
        Retired aggregates cover all tracks; at most 200 recent per-track
        lifetime records are retained/returned, with explicit omitted count.
        """
        if (isinstance(max_lifetimes, bool) or not isinstance(max_lifetimes, int)
                or not 0 <= max_lifetimes <= 200):
            raise ValueError("max_lifetimes must be an integer in [0,200]")
        lifetimes = [dict(item) for item in self._ended]
        lifetimes.extend(self._lifetime(track, self._last_timestamp, "active")
                         for track in self._tracks.values())
        lifetimes.sort(key=lambda item: item["track_id"])
        lifetimes = lifetimes[-max_lifetimes:] if max_lifetimes else []
        opportunities = self._ended_opportunities + sum(track.opportunities for track in self._tracks.values())
        retired = {name: {"count": stats["count"], "min": stats["min"], "max": stats["max"],
                          "mean": stats["sum"] / stats["count"] if stats["count"] else None}
                   for name, stats in self._retired_stats.items()}
        return {"scope": "HOST_DIAGNOSTIC_NO_ID_QUALITY_CLAIM",
                "frames": self._frames, "births": self._next_id - 1,
                "confirmed": self._confirmed_total, "deaths": self._deaths,
                "active": len(self._tracks),
                "active_confirmed": sum(track.confirmed for track in self._tracks.values()),
                "matched_observations": self._observations,
                "predicted_outputs": self._predicted_outputs, "resets": self._resets,
                "last_timestamp": self._last_timestamp,
                "observation_hit_ratio": self._observations / opportunities if opportunities else None,
                "track_lifetimes": lifetimes,
                "track_lifetimes_total": self._next_id - 1,
                "track_lifetimes_omitted": self._next_id - 1 - len(lifetimes),
                "retired_lifetime_aggregates": retired,
                "policy": {"iou_threshold": self.iou_threshold, "max_gap_seconds": self.max_gap_seconds,
                           "min_matched_observations": self.min_hits, "history_size": self.history_size,
                           "association": "global descending IoU, class-aware, track ID then detection-index ties",
                           "prediction": "constant observed-center velocity; latest observed width/height"}}

    def reset(self) -> None:
        """End active tracks and allow a new timestamp origin; never reuse IDs."""
        for track in self._tracks.values():
            self._retire(track, self._last_timestamp, "reset")
        self._tracks.clear()
        self._last_timestamp = None
        self._resets += 1
