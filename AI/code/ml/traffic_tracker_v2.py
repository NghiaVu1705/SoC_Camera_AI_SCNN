"""Bounded multi-object tracker v2 (S1, HOST component, synthetic only).

Implements the frozen contract ``eits.s1.source_synthetic.contract.v2``:

- Association is class-aware and *global*: maximum cardinality first,
  then minimum total cost, on costs quantized to the nearest integer
  microsecond ``round((1 - IoU) * 1e6)`` (denominator 1) — exact on
  the quantized costs, not on unquantized floats. The assignment is
  solved by the frozen ``software/evaluation/matching.py`` core,
  which is reused read-only and never modified.
- Motion is constant velocity from the last two *observed* centers,
  with the last observed width/height. Predictions are validated
  finite before any state mutation.
- Identity is explicit: source_id / epoch_id / frame_id and a finite,
  monotonic source-clock timestamp per update. A source/epoch switch
  is only possible through ``reset()``; track ids are unique and
  monotonically increasing across resets — never reused.
- Strict inputs: detection ids unique per frame; class label an int
  in 0..3; bbox four strict finite reals with x2>x1, y2>y1; score a
  strict finite real in [0, 1]. No bool/string coercion anywhere.
- Whole-update atomicity: any invalid input, identity mismatch,
  duplicate frame, non-monotonic time, prediction failure, or cap
  overflow rejects the entire call with a bounded reason code and
  leaves the full state — counters included — unchanged. Expirations
  are computed prospectively and can free capacity before the cap
  check; nothing is ever silently dropped.
- Coast is not an observation: a coasted track emits
  ``box_kind="predicted"`` with the last observed score explicitly
  marked ``score_kind="last_observed"``. Coast never writes history,
  hits, measurements, or events. Observed history contains only
  actual matched/born detections.
- Ledgers are bounded: active tracks, per-track observed history and
  the retired ledger all have hard caps; retired entries pushed out
  by the cap are counted in ``retired_omitted``, never lost silently.
  Outputs are deep copies; callers cannot mutate internal state.

This component consumes invented synthetic detector sequences only.
It makes no quality claim: no HOTA/IDF1/TrackEval, no real-media
behaviour, no physical vehicle truth.

Repair S1.1 (frozen contract v2, coordinator s1_counterexamples_002):

- ``frame_id`` is a canonical decimal uint64 string (no leading zeros
  except "0", range 0..2**64-1) and must strictly increase within a
  source/epoch; ``timestamp_s`` must strictly increase too. Replay
  protection is constant-memory: only the last frame sequence is
  kept — there is no seen-frame set.
- ``reset()`` requires a source/epoch pair different from the
  current one and clears the clock/sequence origin.
- Every prospective quantity is validated finite *before* commit:
  detection centers and widths/heights, every candidate IoU, and the
  velocity each match would create. Arithmetic overflow/non-finite
  rejects the whole update atomically (no retirement, history, or
  counter mutation, no silent clamp). The tracker's geometry domain
  is plain float arithmetic; a box whose midpoint or size overflows
  float is outside the supported domain and holds
  (``GEOMETRY_NONFINITE``), as does a match whose observed velocity
  would overflow (``VELOCITY_NONFINITE``).

Input-bound amendment: frame parsing is limited to 20 ASCII digits
before conversion; numeric conversion rejects overflow and non-finite
values with bounded codes. Source/epoch identities are limited to 128
UTF-8 bytes and detection ids use the frozen matching core's 80-character
ASCII grammar before any history retention.
"""

from __future__ import annotations

import copy
import importlib.util
import math
import re
from pathlib import Path

SCHEMA = "EITS_TRAFFIC_TRACKER_V2_1"
CONTRACT = "eits.s1.source_synthetic.contract.v2"
UINT64_MAX = 18446744073709551615
MAX_IDENTITY_BYTES = 128
_DETECTION_ID = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.:-]{0,79}", re.ASCII)

IOU_MIN = 0.3
COST_SCALE = 1_000_000
DEFAULT_MAX_GAP_S = 0.3
DEFAULT_MIN_HITS = 3
HARD_MAX_TRACKS = 128
HARD_MAX_DETECTIONS = 128
HARD_MAX_HISTORY = 64
HARD_MAX_RETIRED = 128


class TrackerError(Exception):
    """Bounded reason code for a rejected update; state is unchanged."""

    def __init__(self, code):
        self.code = code
        super().__init__(code)


def _load_matching():
    path = Path(__file__).resolve().parents[1] / "evaluation" / "matching.py"
    spec = importlib.util.spec_from_file_location("eits_frozen_matching", path)
    module = importlib.util.module_from_spec(spec)
    import sys
    sys.modules[spec.name] = module  # frozen core uses dataclasses
    spec.loader.exec_module(module)
    return module


try:
    _MATCHING = _load_matching()
except Exception:  # pragma: no cover - core presence is a deploy fact
    _MATCHING = None


def _finite_real(value, code):
    """Convert built-in int/float only; conversion failure stays bounded."""
    if type(value) not in (int, float):
        raise TrackerError(code)
    try:
        result = float(value)
    except (OverflowError, ValueError, TypeError):
        raise TrackerError(code) from None
    if not math.isfinite(result):
        raise TrackerError(code)
    return result


def _center(box):
    """Plain-float midpoint; may be non-finite for extreme boxes —
    callers validate finiteness before committing such geometry."""
    return ((box[0] + box[2]) / 2.0, (box[1] + box[3]) / 2.0)


def _parse_frame_seq(frame_id):
    """Canonical decimal uint64 string -> int (contract v2)."""
    if type(frame_id) is not str or not (1 <= len(frame_id) <= 20):
        raise TrackerError("FRAME_ID_INVALID")
    if frame_id != "0" and frame_id.startswith("0"):
        raise TrackerError("FRAME_ID_INVALID")
    if not frame_id.isascii() or not frame_id.isdigit():
        raise TrackerError("FRAME_ID_INVALID")
    # Length and ASCII grammar are bounded before either range checking
    # or conversion; no Python decimal-digit limit can leak ValueError.
    if len(frame_id) == 20 and frame_id > str(UINT64_MAX):
        raise TrackerError("FRAME_ID_INVALID")
    return int(frame_id)


def _iou(a, b):
    ix1 = max(a[0], b[0])
    iy1 = max(a[1], b[1])
    ix2 = min(a[2], b[2])
    iy2 = min(a[3], b[3])
    iw = ix2 - ix1
    ih = iy2 - iy1
    if iw <= 0 or ih <= 0:
        return 0.0
    inter = iw * ih
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - inter
    return inter / union if union > 0 else 0.0


class _Track:
    __slots__ = ("track_id", "class_id", "history", "hits", "misses",
                 "born_time_s", "last_time_s", "last_box", "last_score",
                 "prev_center", "prev_time_s")

    def __init__(self, track_id, class_id, time_s, box, score):
        self.track_id = track_id
        self.class_id = class_id
        self.history = []          # observed entries only, bounded
        self.hits = 0
        self.misses = 0
        self.born_time_s = time_s
        self.last_time_s = time_s
        self.last_box = list(box)
        self.last_score = score
        self.prev_center = None    # center of the observation before last
        self.prev_time_s = None

    def velocity(self):
        if self.prev_center is None or self.prev_time_s is None:
            return (0.0, 0.0)
        dt = self.last_time_s - self.prev_time_s
        if dt <= 0:
            return (0.0, 0.0)
        cx, cy = _center(self.last_box)
        return ((cx - self.prev_center[0]) / dt,
                (cy - self.prev_center[1]) / dt)

    def predicted_box(self, time_s):
        vx, vy = self.velocity()
        dt = time_s - self.last_time_s
        w = self.last_box[2] - self.last_box[0]
        h = self.last_box[3] - self.last_box[1]
        bcx, bcy = _center(self.last_box)
        cx = bcx + vx * dt
        cy = bcy + vy * dt
        box = [cx - w / 2.0, cy - h / 2.0, cx + w / 2.0, cy + h / 2.0]
        if not all(math.isfinite(v) for v in box) or not all(
                math.isfinite(v) for v in (vx, vy)):
            raise TrackerError("PREDICTION_NONFINITE")
        return box

    def observe(self, time_s, box, score, detection_id, frame_id,
                history_size):
        self.prev_center = _center(self.last_box)
        self.prev_time_s = self.last_time_s
        self.last_box = list(box)
        self.last_score = score
        self.last_time_s = time_s
        self.hits += 1
        self.misses = 0
        self.history.append({"timestamp_s": time_s, "frame_id": frame_id,
                             "detection_id": detection_id,
                             "bbox": list(box), "score": score})
        if len(self.history) > history_size:
            del self.history[:len(self.history) - history_size]


class TrafficTrackerV2:
    """Bounded class-aware tracker with global assignment (see contract)."""

    def __init__(self, *, max_tracks=64, max_detections=64, history_size=30,
                 max_gap_s=DEFAULT_MAX_GAP_S, min_hits=DEFAULT_MIN_HITS,
                 iou_min=IOU_MIN):
        for name, value, hard in (("max_tracks", max_tracks, HARD_MAX_TRACKS),
                                  ("max_detections", max_detections, HARD_MAX_DETECTIONS),
                                  ("history_size", history_size, HARD_MAX_HISTORY)):
            if type(value) is not int or isinstance(value, bool) \
                    or not (1 <= value <= hard):
                raise TrackerError("CONFIG_CAP_INVALID")
        if type(min_hits) is not int or isinstance(min_hits, bool) or min_hits < 1:
            raise TrackerError("CONFIG_INVALID")
        max_gap_s = _finite_real(max_gap_s, "CONFIG_INVALID")
        iou_min = _finite_real(iou_min, "CONFIG_INVALID")
        if max_gap_s <= 0:
            raise TrackerError("CONFIG_INVALID")
        if not (0.0 < iou_min <= 1.0):
            raise TrackerError("CONFIG_INVALID")
        self._max_tracks = max_tracks
        self._max_detections = max_detections
        self._history_size = history_size
        self._max_gap_s = max_gap_s
        self._min_hits = min_hits
        self._iou_min = iou_min
        self._source_id = None
        self._epoch_id = None
        self._last_frame_seq = None  # constant-memory anti-replay (v2)
        self._last_time_s = None
        self._tracks = {}
        self._retired = []
        self._retired_omitted = 0
        self._next_track_id = 1
        self._counters = {"births": 0, "deaths": 0, "resets": 0,
                          "observed": 0, "coast": 0}

    # ---- identity ----------------------------------------------------

    @staticmethod
    def _identity(value):
        if type(value) is not str or not (1 <= len(value) <= MAX_IDENTITY_BYTES):
            raise TrackerError("IDENTITY_INVALID")
        try:
            encoded = value.encode("utf-8", errors="strict")
        except UnicodeEncodeError:
            raise TrackerError("IDENTITY_INVALID") from None
        if len(encoded) > MAX_IDENTITY_BYTES:
            raise TrackerError("IDENTITY_INVALID")
        return value

    def reset(self, source_id, epoch_id):
        """End the current epoch: retire active tracks, keep id sequence.

        Contract v2: reset requires a source/epoch pair *different*
        from the current one, and clears the clock/frame-sequence
        origin. Track ids are never reused after a reset.
        """
        source_id = self._identity(source_id)
        epoch_id = self._identity(epoch_id)
        if self._source_id is not None \
                and (source_id, epoch_id) == (self._source_id, self._epoch_id):
            raise TrackerError("RESET_SAME_IDENTITY")
        for tid in sorted(self._tracks):
            self._retire(self._tracks[tid], self._last_time_s, "reset")
        self._counters["deaths"] += len(self._tracks)
        self._tracks = {}
        self._counters["resets"] += 1
        self._source_id = source_id
        self._epoch_id = epoch_id
        self._last_frame_seq = None
        self._last_time_s = None

    def _retire(self, track, time_s, reason):
        self._retired.append({
            "track_id": track.track_id, "class_id": track.class_id,
            "hits": track.hits, "born_time_s": track.born_time_s,
            "last_observed_time_s": track.last_time_s,
            "retired_time_s": time_s, "reason": reason})
        if len(self._retired) > HARD_MAX_RETIRED:
            drop = len(self._retired) - HARD_MAX_RETIRED
            del self._retired[:drop]
            self._retired_omitted += drop

    # ---- input validation (no mutation) ------------------------------

    def _validate_detections(self, detections):
        if type(detections) is not list:
            raise TrackerError("INPUT_CONTAINER")
        if len(detections) > self._max_detections:
            raise TrackerError("DETECTION_CAP_EXCEEDED")
        seen = set()
        clean = []
        for det in detections:
            if type(det) is not dict:
                raise TrackerError("INPUT_CONTAINER")
            did = det.get("detection_id")
            if type(did) is not str or not (1 <= len(did) <= 80) \
                    or _DETECTION_ID.fullmatch(did) is None:
                raise TrackerError("DETECTION_ID_INVALID")
            if did in seen:
                raise TrackerError("DUPLICATE_DETECTION_ID")
            seen.add(did)
            cls = det.get("class_id")
            if type(cls) is not int or isinstance(cls, bool) or not (0 <= cls <= 3):
                raise TrackerError("CLASS_INVALID")
            box = det.get("bbox")
            if type(box) not in (list, tuple) or len(box) != 4:
                raise TrackerError("BOX_INVALID")
            box = [_finite_real(v, "BOX_INVALID") for v in box]
            if not (box[2] > box[0] and box[3] > box[1]):
                raise TrackerError("BOX_INVALID")
            score = _finite_real(det.get("score"), "SCORE_INVALID")
            if not (0.0 <= score <= 1.0):
                raise TrackerError("SCORE_INVALID")
            clean.append({"detection_id": did, "class_id": cls,
                          "bbox": box, "score": score})
        return clean

    # ---- update --------------------------------------------------------

    def update(self, *, source_id, epoch_id, frame_id, timestamp_s, detections):
        source_id = self._identity(source_id)
        epoch_id = self._identity(epoch_id)
        frame_seq = _parse_frame_seq(frame_id)
        timestamp_s = _finite_real(timestamp_s, "TIME_INVALID")
        dets = self._validate_detections(detections)
        if self._source_id is None:
            pass  # first update adopts the declared identity
        elif (source_id, epoch_id) != (self._source_id, self._epoch_id):
            raise TrackerError("IDENTITY_MISMATCH")
        if self._last_frame_seq is not None and frame_seq <= self._last_frame_seq:
            raise TrackerError("FRAME_NOT_INCREASING")
        if self._last_time_s is not None and timestamp_s <= self._last_time_s:
            raise TrackerError("TIME_NONMONOTONIC")
        if _MATCHING is None:
            raise TrackerError("MATCHING_CORE_UNAVAILABLE")
        # Prospective geometry: every detection that could be matched
        # or born must have finite center/size in plain float terms.
        for d in dets:
            cx, cy = _center(d["bbox"])
            w = d["bbox"][2] - d["bbox"][0]
            h = d["bbox"][3] - d["bbox"][1]
            if not all(math.isfinite(v) for v in (cx, cy, w, h)):
                raise TrackerError("GEOMETRY_NONFINITE")

        # Prospective expiry frees capacity before any cap check.
        expired = [t for t in self._tracks.values()
                   if timestamp_s - t.last_time_s > self._max_gap_s]
        expired_ids = {t.track_id for t in expired}
        live = [t for t in self._tracks.values()
                if t.track_id not in expired_ids]

        # Predictions are validated finite before any mutation.
        predicted = {t.track_id: t.predicted_box(timestamp_s) for t in live}

        edges = []
        for t in live:
            for d in dets:
                if d["class_id"] != t.class_id:
                    continue
                iou = _iou(predicted[t.track_id], d["bbox"])
                if not math.isfinite(iou):
                    raise TrackerError("GEOMETRY_NONFINITE")
                if iou >= self._iou_min:
                    edges.append({
                        "gt_id": str(t.track_id),
                        "pred_id": d["detection_id"],
                        "cost_num": round((1.0 - iou) * COST_SCALE),
                        "cost_den": 1})
        try:
            result = _MATCHING.match_events(
                [str(t.track_id) for t in live],
                [d["detection_id"] for d in dets], edges)
        except Exception as exc:  # frozen core refused: fail closed
            raise TrackerError("MATCHING_CORE_HOLD") from exc
        pairs = [(int(g), p) for g, p in result.pairs]
        matched_tracks = {tid for tid, _ in pairs}
        matched_dets = {did for _, did in pairs}
        births = [d for d in dets if d["detection_id"] not in matched_dets]
        if len(live) + len(births) > self._max_tracks:
            raise TrackerError("TRACK_CAP_EXCEEDED")
        # Prospective velocities: a match is only committed if the
        # observed velocity it would create is finite (contract v2).
        det_by_id_plan = {d["detection_id"]: d for d in dets}
        live_by_id = {t.track_id: t for t in live}
        for tid, did in pairs:
            track = live_by_id[tid]
            lcx, lcy = _center(track.last_box)
            ncx, ncy = _center(det_by_id_plan[did]["bbox"])
            dt = timestamp_s - track.last_time_s
            vx = (ncx - lcx) / dt
            vy = (ncy - lcy) / dt
            if not (math.isfinite(vx) and math.isfinite(vy)):
                raise TrackerError("VELOCITY_NONFINITE")

        # ---- commit point: everything below is the planned mutation ----
        det_by_id = {d["detection_id"]: d for d in dets}
        for t in expired:
            self._retire(t, timestamp_s, "gap_expired")
            del self._tracks[t.track_id]
        self._counters["deaths"] += len(expired)
        emitted = []
        for tid, did in sorted(pairs):
            track = self._tracks[tid]
            d = det_by_id[did]
            track.observe(timestamp_s, d["bbox"], d["score"], did,
                          frame_id, self._history_size)
            emitted.append(self._emit(track, "observed", d["bbox"], d["score"]))
        coasted = 0
        for t in sorted(live, key=lambda x: x.track_id):
            if t.track_id in matched_tracks:
                continue
            t.misses += 1
            coasted += 1
            emitted.append(self._emit(t, "predicted", predicted[t.track_id],
                                      t.last_score))
        for d in births:
            track = _Track(self._next_track_id, d["class_id"], timestamp_s,
                           d["bbox"], d["score"])
            self._next_track_id += 1
            self._tracks[track.track_id] = track
            track.observe(timestamp_s, d["bbox"], d["score"],
                          d["detection_id"], frame_id, self._history_size)
            emitted.append(self._emit(track, "observed", d["bbox"], d["score"]))
        self._counters["births"] += len(births)
        self._counters["observed"] += len(pairs) + len(births)
        self._counters["coast"] += coasted
        if self._source_id is None:
            self._source_id, self._epoch_id = source_id, epoch_id
        self._last_frame_seq = frame_seq
        self._last_time_s = timestamp_s
        return self._snapshot(source_id, epoch_id, frame_id, timestamp_s,
                              emitted)

    def _emit(self, track, box_kind, box, score):
        return {"track_id": track.track_id, "class_id": track.class_id,
                "bbox": list(box), "box_kind": box_kind,
                "score": score,
                "score_kind": "measured" if box_kind == "observed"
                else "last_observed",
                "hits": track.hits, "misses": track.misses,
                "confirmed": track.hits >= self._min_hits,
                "history": copy.deepcopy(track.history)}

    def _snapshot(self, source_id, epoch_id, frame_id, timestamp_s, emitted):
        return copy.deepcopy({
            "schema": SCHEMA, "contract": CONTRACT,
            "source_id": source_id, "epoch_id": epoch_id,
            "frame_id": frame_id, "timestamp_s": timestamp_s,
            "tracks": sorted(emitted, key=lambda e: e["track_id"]),
            "active_count": len(self._tracks),
            "retired": self._retired,
            "retired_omitted": self._retired_omitted,
            "counters": self._counters,
        })

    def state(self):
        """Deep-copied ledger view (no frame emission)."""
        return copy.deepcopy({
            "schema": SCHEMA, "contract": CONTRACT,
            "source_id": self._source_id, "epoch_id": self._epoch_id,
            "last_time_s": self._last_time_s,
            "last_frame_sequence": self._last_frame_seq,
            "active_count": len(self._tracks),
            "active_track_ids": sorted(self._tracks),
            "retired": self._retired,
            "retired_omitted": self._retired_omitted,
            "counters": self._counters,
            "next_track_id": self._next_track_id,
        })
