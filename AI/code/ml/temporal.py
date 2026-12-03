"""Pinned HELMET source records and chronology, not canonical supervision.

Run this file directly for stdlib-only metadata inspection; importing the
software.ml package also invokes that package's existing Torch initializer.
No targets, model/state execution, training approval, or file outputs exist here.
Only explicit preprocess_to_numpy() imports Pillow/NumPy and applies frozen P0.
"""

from __future__ import annotations

import argparse
from collections import Counter, defaultdict
from contextlib import ExitStack
import csv
from dataclasses import dataclass, field
import hashlib
import io
import json
import os
from pathlib import Path, PurePosixPath
import re
import stat
from typing import Any

SCHEMA = "EITS_HELMET_TEMPORAL_SOURCE_ONLY_1"
PROJECT = Path(__file__).resolve().parents[2]
CORPUS = "data/raw/helmet_temporal_v1"
INVENTORY_SHA256 = "bd7564b582830d2230bc8bf81ccd6ea2f3492bfbe58e07d8b53e7e8591fbac1a"
FRAMES_SHA256 = "56566ed96a7588aa4c3332fe24f18908b3ad7d832c8dcf3eab4f9ca84686d294"
PREPROCESS_SHA256 = "acb62dd3ca403a7560a2eb7c6c73c3e49353eba79c834dfac67be5461f3e6d99"
SITE_GROUP = "helmet:site:Yangon_II"
NOMINAL_INTERVAL_NS = 100_000_000
TIME_PROVENANCE = "publisher_10fps_frame_index_relative_only_not_measured_PTS_or_board_time"
SOURCE_FIELDS = ("track_id", "frame_id", "x", "y", "w", "h", "label")
CLIPS = (
    ("Yangon_II_24", "709bed6441591f646408e7a68ed86c2b4e72b5e550da61324386e5d7a29d36a6", 310, 4),
    ("Yangon_II_23", "aec7dc7668fe55f1abcf6f13130c4b886054bb0c7962fd5bda385754ae32707f", 367, 9),
    ("Yangon_II_22", "324232150911d3028f811e8f8b3b50077bba018750fdee92827924b2961c794e", 388, 7),
    ("Yangon_II_38", "020b8b27d9f4ac39b409b166a6d708bc61f71b5ff9823703dc2949faad5d9ad7", 205, 4),
    ("Yangon_II_15", "6908b2c44f6c78b59c487e9372a3caa8b2519a1e39d77d9d611d0be80b241823", 256, 5),
)
CSV_PINS = {clip: digest for clip, digest, _, _ in CLIPS}
P0_SPEC = {
    "decode": "RGB_or_L_replicate_no_EXIF_no_colorprofile",
    "resize": "integer_half_up_aspect_fit", "sample": "nearest_pixel_center_floor_tie_higher",
    "padding": "center_u8_128_odd_bottom_right", "normalize": "FP32_(u8-128)/128",
    "ocr_gray": "(77R+150G+29B+128)>>8", "helmet_hw": [96, 96], "ocr_hw": [32, 160],
}


class TemporalSourceError(ValueError):
    pass


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise TemporalSourceError(message)


def _sha(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def _digest(value: Any) -> str:
    _require(isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}", value) is not None,
             "Expected lowercase SHA256 source identity")
    return value


def _strict_json(raw: bytes) -> Any:
    def pairs(items):
        result = {}
        for key, value in items:
            _require(key not in result, "Duplicate JSON key in pinned source")
            result[key] = value
        return result
    def bad_constant(value):
        raise TemporalSourceError(f"Nonfinite JSON constant: {value}")
    return json.loads(raw, object_pairs_hook=pairs, parse_constant=bad_constant)


def _read_pinned(relative: str, expected: str, maximum: int) -> bytes:
    """Bounded regular-file reads through no-follow directory/file descriptors."""
    path = PurePosixPath(relative)
    _require(not path.is_absolute() and str(path) == relative and "\\" not in relative
             and "\x00" not in relative and all(x not in (".", "..") for x in path.parts),
             "Unsafe source path")
    _require(relative.startswith(CORPUS + "/") or relative == "configs/preprocessing.json",
             "Source read outside the fixed corpus/P0 boundary")
    _require(Path(__file__).absolute() == PROJECT / "software/ml/temporal.py", "Source loader must execute from its anchored project location")
    directory_flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    # Anchor at trusted '/' and resolve every absolute/relative component
    # beneath an already-open directory FD. No check-then-fullpath open.
    # Register each FD immediately; ExitStack closes in reverse order even
    # when a later component, file open, bound check, read, or hash fails.
    with ExitStack() as cleanup:
        current = os.open("/", directory_flags)
        cleanup.callback(os.close, current)
        for component in PROJECT.parts[1:] + path.parts[:-1]:
            current = os.open(component, directory_flags, dir_fd=current)
            cleanup.callback(os.close, current)
        descriptor = os.open(path.parts[-1], os.O_RDONLY | os.O_NOFOLLOW, dir_fd=current)
        cleanup.callback(os.close, descriptor)
        before = os.fstat(descriptor)
        _require(stat.S_ISREG(before.st_mode) and before.st_nlink == 1
                 and 0 < before.st_size <= maximum, "Source file type/link/size exceeds boundary")
        pieces, remaining = [], before.st_size
        while remaining:
            piece = os.read(descriptor, min(remaining, 1024 * 1024))
            _require(bool(piece), "Truncated source read")
            pieces.append(piece)
            remaining -= len(piece)
        _require(not os.read(descriptor, 1), "Source grew during bounded read")
        after = os.fstat(descriptor)
        _require((before.st_dev, before.st_ino, before.st_size, before.st_mtime_ns, before.st_ctime_ns)
                 == (after.st_dev, after.st_ino, after.st_size, after.st_mtime_ns, after.st_ctime_ns),
                 "Source mutated during access")
        raw = b"".join(pieces)
        _require(_sha(raw) == _digest(expected), "Pinned source file bytes changed")
        return raw


@dataclass(frozen=True)
class SourceOnlyMasks:
    # Availability declarations only, never dense targets or prediction masks.
    vehicle_head_channels: tuple[bool, ...] = field(default=(False,) * 8, init=False)
    rider_head_channels: tuple[bool, ...] = field(default=(False,) * 13, init=False)
    helmet_roi_class: bool = field(default=False, init=False)
    plate_corners: bool = field(default=False, init=False)
    ocr_ctc: bool = field(default=False, init=False)
    event_signal_speed_count: bool = field(default=False, init=False)
    background_negatives_available: bool = field(default=False, init=False)


@dataclass(frozen=True)
class PublisherObservation:
    source_clip: str
    track_id: str
    clip_track_id: str
    frame_id: int
    x: int
    y: int
    w: int
    h: int
    label: str
    csv_path: str
    csv_sha256: str
    csv_line_number: int
    raw_csv_row_bytes: bytes  # Exact publisher bytes, including original line ending.
    source_unit: str = field(default="publisher_motorcycle_plus_rider_composite_tracking_item", init=False)
    canonical_target_generated: bool = field(default=False, init=False)


@dataclass(frozen=True)
class SourceFrame:
    sample_id: str
    source_clip: str
    source_frame_id: int
    site_group_id: str
    clip_group_id: str
    image_path: str
    image_sha256: str
    image_bytes: int
    observations: tuple[PublisherObservation, ...]
    nominal_elapsed_ns: int
    width: int = field(default=1920, init=False)
    height: int = field(default=1080, init=False)
    time_provenance: str = field(default=TIME_PROVENANCE, init=False)
    publisher_split: str = field(default="training", init=False)
    source_role: str = field(default="internal_train_only_source_material", init=False)
    annotation_status: str = field(default="source_existing_provisional", init=False)
    completeness: str = field(default="UNKNOWN_for_other_road_users_heads_riders_parents_visibility_events", init=False)
    masks: SourceOnlyMasks = field(default_factory=SourceOnlyMasks, init=False)
    training_permitted: bool = field(default=False, init=False)
    independent_gold: bool = field(default=False, init=False)
    measured_pts_ns: None = field(default=None, init=False)
    board_time_ns: None = field(default=None, init=False)
    absolute_recording_time: None = field(default=None, init=False)


@dataclass(frozen=True)
class SourceWindow:
    window_id: str
    policy: str
    frames: tuple[SourceFrame, ...]
    inventory_sha256: str = field(default=INVENTORY_SHA256, init=False)
    frames_manifest_sha256: str = field(default=FRAMES_SHA256, init=False)
    reset_before_first_frame: bool = field(default=True, init=False)
    carry_state_across_windows: bool = field(default=False, init=False)
    expected_source_frame_step: int = field(default=1, init=False)
    nominal_interval_ns: int = field(default=NOMINAL_INTERVAL_NS, init=False)
    training_permitted: bool = field(default=False, init=False)
    canonical_development_sample: bool = field(default=False, init=False)


@dataclass(frozen=True)
class PreprocessedSource:
    sample_id: str
    chw_fp32: Any  # NumPy array; no Torch import, graph call, or canonical target.
    valid_hw: Any
    geometry: dict[str, Any]
    preprocess_sha256: str = field(default=PREPROCESS_SHA256, init=False)
    training_permitted: bool = field(default=False, init=False)
    canonical_target_generated: bool = field(default=False, init=False)


class HelmetTemporalSource:
    """Source-only window loader; every __getitem__ verifies selected image bytes.

    Construction/metadata_summary() read only pinned manifests and five TRAIN
    CSVs. There is no implicit training gate override or model-context conversion.
    Each access rechecks source metadata/CSV plus that window's original JPEGs.
    """
    def __init__(self, window_size: int = 4) -> None:
        _require(type(window_size) is int and window_size in (4, 8), "Choose T4 or T8-plus-T4-tail only")
        self.window_size = window_size
        self.policy = "T4_STRIDE4_SOURCE_ONLY_V1" if window_size == 4 else "T8_PLUS_T4_TAIL_SOURCE_ONLY_V1"
        self._inventory, manifest = self._snapshot()
        self._observations = {clip: self._parse_csv(clip, digest, boxes, tracks)
                              for clip, digest, boxes, tracks in CLIPS}
        self._frames = self._parse_frames(manifest)
        self._by_id = {frame.sample_id: frame for frame in self._frames}
        self._windows = []
        for clip, _, _, _ in CLIPS:
            members = tuple(frame for frame in self._frames if frame.source_clip == clip)
            for start in range(0, 100, window_size):
                chosen = members[start:min(start + window_size, 100)]
                _require(len(chosen) in (4, 8), "Incomplete source window; never pad or repeat")
                ids = tuple(f.source_frame_id for f in chosen)
                _require(ids == tuple(range(ids[0], ids[0] + len(chosen))), "Window gap/order failure")
                wid = f"helmet_source:{FRAMES_SHA256}:{self.policy}:{clip}:{ids[0]:03d}-{ids[-1]:03d}"
                self._windows.append(SourceWindow(wid, self.policy, chosen))
        identities = [f.sample_id for w in self._windows for f in w.frames]
        _require(len(self._windows) == (125 if window_size == 4 else 65)
                 and len(identities) == len(set(identities)) == 500
                 and set(identities) == set(self._by_id), "Window policy drops/repeats/crosses source frames")
        self._windows = tuple(self._windows)

    @staticmethod
    def _snapshot() -> tuple[dict[str, Any], bytes]:
        inventory = _strict_json(_read_pinned(f"{CORPUS}/inventory.json", INVENTORY_SHA256, 128 * 1024))
        raw = _read_pinned(f"{CORPUS}/frames.jsonl", FRAMES_SHA256, 2 * 1024 * 1024)
        _require(inventory["schema"] == "helmet-temporal-source-intake-v1"
                 and inventory["mode"] == "materialized_source_intake"
                 and inventory["materialized_frames"] == 500
                 and inventory["frame_manifest_sha256"] == FRAMES_SHA256
                 and inventory["selection"]["clips"] == [c[0] for c in CLIPS]
                 and inventory["selection"]["frames"] == 500
                 and inventory["selection"]["boxes"] == 1526
                 and inventory["selection"]["clip_scoped_tracks"] == 29
                 and inventory["selection"]["group_id"] == SITE_GROUP
                 and inventory["selection"]["internal_validation_frames"] == 0
                 and inventory["selection"]["publisher_split"] == "training"
                 and inventory["selection"]["publisher_test_payload_opened"] is False
                 and inventory["selection"]["independent_gold"] is False,
                 "Pinned intake schema/group/split/count mismatch")
        return inventory, raw

    @staticmethod
    def _parse_csv(clip: str, digest: str, boxes: int, track_count: int) -> dict[int, tuple[PublisherObservation, ...]]:
        relative = f"{CORPUS}/annotations/{clip}.csv"
        raw = _read_pinned(relative, digest, 100 * 1024)
        raw_lines = raw.splitlines(keepends=True)
        reader = csv.reader(io.StringIO(raw.decode("utf-8-sig"), newline=""))
        _require(tuple(next(reader)) == SOURCE_FIELDS, "Publisher CSV header changed")
        by_frame, by_track, seen = defaultdict(list), defaultdict(list), set()
        previous_line = 1
        for values in reader:
            _require(len(values) == 7 and reader.line_num == previous_line + 1, "Malformed/multiline publisher row")
            previous_line = reader.line_num
            track, frame, x, y, w, h, label = values
            _require(re.fullmatch(r"_[A-Za-z0-9]+", track) is not None, "Malformed publisher track ID")
            _require(re.fullmatch(r"D(?:NoHelmet|Helmet)(?:P[12](?:NoHelmet|Helmet)){0,2}", label) is not None,
                     "Unexpected class in this pinned TRAIN subset")
            _require(all(re.fullmatch(r"[0-9]+", v) is not None for v in (frame, x, y, w, h)), "Noninteger source coordinate/frame")
            fid, px, py, pw, ph = map(int, (frame, x, y, w, h))
            _require(1 <= fid <= 100 and px >= 0 and py >= 0 and pw > 0 and ph > 0
                     and px + pw <= 1920 and py + ph <= 1080, "Publisher observation outside source bounds")
            _require((track, fid) not in seen, "Duplicate source track/frame row")
            seen.add((track, fid))
            by_track[track].append((fid, label))
            by_frame[fid].append(PublisherObservation(clip, track, f"{clip}:{track}", fid, px, py, pw, ph,
                label, relative, digest, reader.line_num, raw_lines[reader.line_num - 1]))
        _require(len(seen) == boxes and len(by_track) == track_count and set(by_frame) == set(range(1, 101)),
                 "Pinned publisher row/track/frame coverage mismatch")
        for entries in by_track.values():
            ids = sorted(item[0] for item in entries)
            _require(ids == list(range(ids[0], ids[-1] + 1)) and len({x[1] for x in entries}) == 1,
                     "Publisher track gap/class inconsistency")
        return {fid: tuple(entries) for fid, entries in by_frame.items()}

    def _parse_frames(self, raw: bytes) -> tuple[SourceFrame, ...]:
        rows = tuple(_strict_json(line) for line in raw.splitlines())
        _require(len(rows) == 500, "Pinned frame manifest count mismatch")
        result, hashes = [], set()
        expected_order = [(clip, fid) for clip, _, _, _ in CLIPS for fid in range(1, 101)]
        for row, (clip, fid) in zip(rows, expected_order):
            image = f"{CORPUS}/images/{clip}/{fid:02d}.jpg"
            sid = f"helmet_temporal:{clip}:{fid:03d}"
            _require(row["schema"] == "helmet-temporal-source-intake-v1" and row["sample_id"] == sid
                     and row["source_clip"] == clip and type(row["source_frame_id"]) is int and row["source_frame_id"] == fid
                     and row["site_group_id"] == SITE_GROUP and row["clip_group_id"] == f"helmet:clip:{clip}"
                     and row["track_id_namespace"] == f"{clip}:publisher_track_id"
                     and row["publisher_split"] == "training" and row["independent_gold"] is False
                     and row["role"] == "internal_train_only_source_material"
                     and row["task"] == "publisher_motorcycle_helmet_temporal"
                     and row["image_path"] == image and row["width"] == 1920 and row["height"] == 1080
                     and row["publisher_annotation_csv"] == f"{CORPUS}/annotations/{clip}.csv"
                     and row["publisher_annotation_csv_sha256"] == CSV_PINS[clip]
                     and row["publisher_annotation_unchanged"] is True and row["publisher_nominal_fps"] == 10
                     and row["nominal_relative_time_seconds"] == (fid - 1) / 10
                     and row["integrity"]["source_member"] == f"part_7/{clip}/{fid:02d}.jpg",
                     "Frame source identity/order/path/group/time mismatch")
            digest = _digest(row["image_sha256"])
            size = row["integrity"]["uncompressed_bytes"]
            _require(digest == row["integrity"]["image_sha256"] and digest not in hashes
                     and type(size) is int and 0 < size <= 4 * 1024 * 1024, "Frame hash/size/duplicate mismatch")
            hashes.add(digest)
            result.append(SourceFrame(sid, clip, fid, SITE_GROUP, f"helmet:clip:{clip}", image, digest, size,
                self._observations[clip][fid], (fid - 1) * NOMINAL_INTERVAL_NS))
        _require(sum(f.image_bytes for f in result) == 162164602
                 and sum(len(f.observations) for f in result) == 1526, "Pinned byte/observation totals mismatch")
        return tuple(result)

    def _check_clip_snapshot(self, clip: str) -> None:
        self._snapshot()
        _read_pinned(f"{CORPUS}/annotations/{clip}.csv", CSV_PINS[clip], 100 * 1024)

    def __len__(self) -> int:
        return len(self._windows)

    def __iter__(self):
        for index in range(len(self)):
            yield self[index]  # Same image/snapshot integrity checks as indexed access.

    def __getitem__(self, index: int) -> SourceWindow:
        _require(type(index) is int and 0 <= index < len(self), "Window index outside fixed source corpus")
        window = self._windows[index]
        clip = window.frames[0].source_clip
        self._check_clip_snapshot(clip)
        previous = None
        for frame in window.frames:
            _require(frame.source_clip == clip and frame.site_group_id == SITE_GROUP
                     and frame.training_permitted is False, "Source window group/permission changed")
            if previous is not None:
                _require(frame.source_frame_id == previous.source_frame_id + 1
                         and frame.nominal_elapsed_ns - previous.nominal_elapsed_ns == NOMINAL_INTERVAL_NS,
                         "Source window order/gap failure")
            raw = _read_pinned(frame.image_path, frame.image_sha256, 4 * 1024 * 1024)
            _require(len(raw) == frame.image_bytes, "Immutable source JPEG size changed")
            previous = frame
        return window

    def original_jpeg_bytes(self, sample_id: str) -> bytes:
        _require(isinstance(sample_id, str) and sample_id in self._by_id, "Unknown source sample ID")
        frame = self._by_id[sample_id]
        self._check_clip_snapshot(frame.source_clip)
        raw = _read_pinned(frame.image_path, frame.image_sha256, 4 * 1024 * 1024)
        _require(len(raw) == frame.image_bytes, "Immutable source JPEG size changed")
        return raw

    def metadata_summary(self) -> dict[str, Any]:
        self._snapshot()
        for clip, digest, _, _ in CLIPS:
            _read_pinned(f"{CORPUS}/annotations/{clip}.csv", digest, 100 * 1024)
        return {"schema": SCHEMA, "window_policy": self.policy, "windows": len(self), "source_frames": 500,
            "window_length_counts": dict(Counter(len(w.frames) for w in self._windows)),
            "source_observations": 1526, "clip_scoped_tracks": 29, "site_group_id": SITE_GROUP,
            "publisher_split": "training", "internal_validation_frames": 0, "training_permitted": False,
            "inventory_sha256": INVENTORY_SHA256, "frames_sha256": FRAMES_SHA256,
            "image_integrity_policy": "Every window/original_jpeg_bytes/preprocess access verifies selected original JPEG hash and size; metadata_summary does not open images",
            "time_provenance": TIME_PROVENANCE, "measured_pts_available": False,
            "canonical_supervision_available": False, "background_negatives_available": False,
            "source_project": self._inventory["source_project"], "dataset_license": dict(self._inventory["license"]),
            "source_csv_sha256": dict(CSV_PINS), "whole_zip_sha256_status": "NOT_VERIFIED_PARTIAL_RANGE_INTAKE",
            "limits": ["Composite tracking items are not vehicle-only/head/rider/parent/ground-contact GT.",
                "No composite-class to ROI-class conversion, dense target placement, loss bridge, or state/model execution.",
                "Same-site source-only windows have no independent validation/quality or target30fps claim."]}

    def preprocess_to_numpy(self, sample_id: str, *, expected_p0_sha256: str) -> PreprocessedSource:
        """Explicit optional P0 geometry only; no Torch/targets/model/training gate."""
        _require(expected_p0_sha256 == PREPROCESS_SHA256, "Caller must explicitly bind frozen P0 identity")
        config = _strict_json(_read_pinned("configs/preprocessing.json", PREPROCESS_SHA256, 64 * 1024))
        _require(config["schema"] == "EITS_NEXT_PREPROCESS_1" and config["revision"] == "P0"
                 and config["status"] == "DEVELOPMENT_CANDIDATE" and config["spec"] == P0_SPEC
                 and config["graphs"]["perception_coarse"]["target_hw"] == [384, 640]
                 and config["graphs"]["perception_coarse"]["channels"] == 3,
                 "Frozen P0 preprocessing contract mismatch")
        raw = self.original_jpeg_bytes(sample_id)
        import numpy as np
        from PIL import Image
        with Image.open(io.BytesIO(raw)) as image:
            _require(image.format == "JPEG" and image.mode in {"RGB", "L"} and image.size == (1920, 1080),
                     "Source JPEG format/mode/geometry differs from P0")
            mode = image.mode
            image.load()
            pixels = np.asarray(image, dtype=np.uint8)
            pixels = np.repeat(pixels[:, :, None], 3, axis=2) if mode == "L" else pixels.copy()
        # Exact 1920x1080 ->640x360 plus12 rows each side; P0 nearest centers.
        ys = ((2 * np.arange(360, dtype=np.int64) + 1) * 1080) // 720
        xs = ((2 * np.arange(640, dtype=np.int64) + 1) * 1920) // 1280
        canvas = np.full((384, 640, 3), 128, dtype=np.uint8)
        canvas[12:372] = pixels[ys[:, None], xs[None, :], :]
        valid = np.zeros((384, 640), dtype=np.bool_)
        valid[12:372] = True
        values = (canvas.astype(np.float32) - np.float32(128)) / np.float32(128)
        chw = np.ascontiguousarray(values.transpose(2, 0, 1))
        return PreprocessedSource(sample_id, chw, valid, {"source_wh": [1920, 1080], "target_hw": [384, 640],
            "resized_hw": [360, 640], "padding_tblr": [12, 12, 0, 0], "scale_x_rational": [640, 1920],
            "scale_y_rational": [360, 1080], "decoded_mode": mode, "contract": "P0_DEVELOPMENT_CANDIDATE",
            "source_boxes_unchanged": True, "canonical_target_generated": False})


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--window-size", type=int, choices=(4, 8), default=4)
    parser.add_argument("--window", type=int, help="Explicitly verify this window's original JPEG bytes, then print source metadata only")
    args = parser.parse_args()
    dataset = HelmetTemporalSource(args.window_size)
    report = dataset.metadata_summary()
    if args.window is not None:
        window = dataset[args.window]
        report["accessed_window"] = {"window_id": window.window_id, "frames": [f.sample_id for f in window.frames],
            "source_frame_ids": [f.source_frame_id for f in window.frames], "verified_original_jpeg_sha256": [f.image_sha256 for f in window.frames],
            "observations": sum(len(f.observations) for f in window.frames), "reset_required": True,
            "training_permitted": False, "canonical_targets": "NONE"}
    print(json.dumps(report, sort_keys=True, indent=2, allow_nan=False))


if __name__ == "__main__":
    try:
        main()
    except (TemporalSourceError, OSError, ValueError, KeyError, StopIteration) as error:
        raise SystemExit(f"Temporal source loader failed: {error}") from None
