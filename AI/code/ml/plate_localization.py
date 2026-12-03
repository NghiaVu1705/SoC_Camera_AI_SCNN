"""M1C12T deterministic, approval-gated development plate target adapter.

Contract: docs/data_models.md [64208:74048], 9840B / 40LF,
SHA256 a66249aae1f0f284f52baee25bb2164eaa6a2cf2be61ec37892b521bf9011db4.
This module does not build/evaluate a model or loss, optimize, infer, export,
write artifacts, serve requests or call a subprocess/network. The only public
entry point reads the fixed root approval and returns eight ordered records and
an eight-row ledger. Three held records have no tensors. All original label
files are hashed as opaque bytes; their values are never parsed or projected.

RGB decoding/target construction is permitted only after the complete frozen
metadata chain and every original file identity have passed. Guards are repeated
before crop admission and before return. These are point-in-time guards, not an
interprocess transaction. Encoding and manual provenance are development-only;
they do not qualify production coordinates, readability, rectification or gold.
"""
from __future__ import annotations

from contextlib import ExitStack
from dataclasses import dataclass
from datetime import datetime, timedelta
from fractions import Fraction
import hashlib
import io
import json
import math
import os
from pathlib import Path, PurePosixPath
import re
import stat
from typing import Any
from uuid import UUID

PROJECT = Path(__file__).resolve().parents[2]
APPROVAL = "configs/plate_localization_adapter_001.json"
SOURCE = "software/ml/plate_localization.py"

def _read_document_resource(files) -> bytes:
    from software.contract_resources import (SPECIFICATION_PATH, MAX_SPECIFICATION_BYTES,
                                             extract_contract_resource, ContractResourceError)
    container = files.read(SPECIFICATION_PATH, 0o644, MAX_SPECIFICATION_BYTES)
    try:
        document = extract_contract_resource(container, DOCUMENT)
    except ContractResourceError as error:
        raise PlateAdapterHold("document_resource_drift") from error
    _need(0 < len(document) <= 1024 * 1024, "document_payload_bound")
    return document

DOCUMENT = "docs/data_models.md"
CONTRACT = {"path": DOCUMENT, "offset": 64208, "bytes": 9840,
            "sha256": "a66249aae1f0f284f52baee25bb2164eaa6a2cf2be61ec37892b521bf9011db4"}
GUIDE = {"path": DOCUMENT, "offset": 47199, "bytes": 17009,
         "sha256": "ea02ac0dd8f2a2e78d800675281fe027d13ae2e49d45b5500c9d74659c1d8bad"}
SESSION_ID = "plate_geometry_001"
SESSION_DIR = "data/curated/manual_plate_geometry_v1/session_001"
FROZEN_F = "b93bac8ac22494e365411ac9e2d3feeaccb4481bf9d32e75f87bc0101ffef1bb"
FROZEN_T = "1d9e82021c9da99a303a56add41408d0268dfd7c8b6c6610a2e2b0ae568a695e"
# Insertion order here is the required approval.inputs member order.
INPUTS = {
    "session": (SESSION_DIR + "/session.json", "5e790792a63942d7fd0221c8983d4e5b77e25df10c81114ed076e792abd7dcc8", 950, 0o600),
    "journal": (SESSION_DIR + "/journal.jsonl", "e41ad9912f359c3e781a8e32ba49e0d19181f6089f3fad20632656b4a941bb75", 52002, 0o600),
    "terminal": (SESSION_DIR + "/terminal.json", "f261550f8a623b99880d68b30f810baee800c635d8c0f1d7325d47778f97e4fd", 1228, 0o600),
    "cohort": ("data/manifests/manual_plate_geometry_cohort_001.json", "b532c5dcd7f3d7b1a0c34f939c7febe71c4680a3e1e70ae052fe6e72e5ba52d5", 17306, 0o644),
    "manual_config": ("configs/manual_plate_geometry_001.json", "a76733dde9c242f4db03d515ab0d3088a01ee3ae1ca675bb546fd6c5f59b3a61", 733, 0o600),
    "manual_server": ("scripts/manual_plate_geometry_server.py", "04cc2bcdf9ce0198ccbda22385bb38c2d731c26a91cbb2e6da9184af30957086", 71743, 0o644),
    "inventory": ("data/curated/development_v1/inventory.json", "f3386c0f4c966396124fad5826b3500a49299c99aae3f0d40e57fc4e289bc835", 2982588, 0o644),
    "internal_train": ("data/curated/development_v1/internal_train.jsonl", "79f6f3cfb6ff7c673b62d9cbd73ac8d23e5850d8e2fac71e803a579391ee6e4a", 44430277, 0o644),
    "summary": ("data/manifests/manual_plate_geometry_summary_001.json", "3f516b0c15395e15322a7df9a32f8d419558695d78dd9e0f5a44a94e906b336d", 10515, 0o600),
    "graph_config": ("configs/research_graphs.json", "b3113a956dcb88a5441b7122f4b63429345c5fd14f6d8f50adb12a4cafedcda7", 314578, 0o644),
    "graph_source": ("software/ml/graphs.py", "dcd7e4b035afc6d17bde0ba344ea8bae113eef97d5e4237931c5d2023306e885", 3999, 0o644),
    "model_source": ("software/ml/model.py", "154300a98dedc3ad8f56810d75584267816253d0a9eecc5ccbececb4932fadde", 13672, 0o644),
    "loss_source": ("software/ml/losses.py", "4dd81a527f0473fa3b23cb6d47d15eb72a9b58632a088f5dbdda716e8fc0e53f", 8817, 0o644),
    "preprocessing_config": ("configs/preprocessing.json", "acb62dd3ca403a7560a2eb7c6c73c3e49353eba79c834dfac67be5461f3e6d99", 2472, 0o644),
    "preprocessing_source": ("software/ml/preprocess.py", "17f57b1806e06fa75c09f3abfd321b075afb70b92dc95ae68ebc10d4e1f0d989", 5195, 0o644),
    "model_training_config": ("configs/model_training.json", "4d54095ceedd7de9362af0c8dc4aa7026a3f64288158e32a26691b74e21bf063", 5445, 0o644),
}
FLAGS = {"adapter_authorized": True, "pixel_decode_authorized": True,
         "optimizer_authorized": False, "inference_authorized": False,
         "checkpoint_authorized": False, "export_authorized": False,
         "validation_test_authorized": False, "independent_gold": False}
CAPS = {"cards": 8, "vehicle_ROIs_per_card": 1, "plates_per_card": 2,
        "ignore_rectangles_per_card": 8, "semantic_submissions": 16}
SAMPLES = ("plate:000394", "plate:002796", "plate:000291", "plate:002283",
           "plate:000994", "plate:002307", "plate:001352", "plate:001878")
RESIZE = ((152, 128, 20, 20), (171, 128, 10, 11), (178, 128, 7, 7),
          (154, 128, 19, 19), None, (52, 128, 70, 70),
          (84, 128, 54, 54), (97, 128, 47, 48))
ANCHORS = (((13, 13),), ((8, 11),), ((11, 13),), (), (), (), ((11, 12),), ((7, 11),))
NEGATIVES = (243, 0, 321, 0, 0, 0, 121, 131)
QUADS = (1, 0, 1, 0, 0, 0, 1, 0)
ENCODING = "M1C12T_DEVELOPMENT_ONLY_ENCODING_1"
SHA_RE = re.compile(r"[0-9a-f]{64}\Z")
NOTE_MAX = 1000


class PlateAdapterHold(ValueError):
    """Structured fail-closed disposition; no partial card collection is returned."""

    def __init__(self, code: str, card_index: int | None = None) -> None:
        self.code, self.card_index = code, card_index
        super().__init__(f"M1C12T_HOLD:{code}:card={card_index}")


def _need(condition: bool, code: str, card: int | None = None) -> None:
    if not condition:
        raise PlateAdapterHold(code, card)


def _keys(value: Any, names: str | tuple[str, ...]) -> None:
    expected = set(names.split() if isinstance(names, str) else names)
    _need(type(value) is dict and set(value) == expected, "object_keys")


def _int(value: Any, low: int = 0, high: int = (1 << 63) - 1) -> int:
    _need(type(value) is int and low <= value <= high, "integer_type_or_range")
    return value


def _text(value: Any, maximum: int = NOTE_MAX) -> str:
    _need(type(value) is str and len(value) <= maximum, "string_type_or_bound")
    value.encode("utf-8", "strict")
    return value


def _digest(value: Any) -> str:
    _need(type(value) is str and SHA_RE.fullmatch(value) is not None, "sha256_type")
    return value


def _canonical(value: Any) -> bytes:
    return (json.dumps(value, sort_keys=True, separators=(",", ":"),
                       ensure_ascii=False, allow_nan=False) + "\n").encode("utf-8")


def _hash(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def _same(left: Any, right: Any) -> bool:
    # Byte comparison distinguishes bool/int and preserves exact ns integers.
    return _canonical(left) == _canonical(right)


def _json(raw: bytes, *, allow_float: bool = False) -> Any:
    def pairs(items):
        result = {}
        for key, value in items:
            _need(key not in result, "duplicate_json_key")
            result[key] = value
        return result

    def forbidden(value):
        raise PlateAdapterHold("nonfinite_or_float_json")

    def finite_number(text):
        value = float(text)
        _need(math.isfinite(value), "nonfinite_json_number")
        return value

    return json.loads(raw.decode("utf-8", "strict"), object_pairs_hook=pairs,
                      parse_constant=forbidden, parse_float=finite_number if allow_float else forbidden)


def _utc(value: Any) -> None:
    text = _text(value, 64)
    stamp = datetime.fromisoformat(text)
    _need(stamp.tzinfo is not None and stamp.utcoffset() == timedelta(0)
          and stamp.isoformat() == text, "utc_format")


def _relative(value: Any) -> PurePosixPath:
    text = _text(value, 512)
    path = PurePosixPath(text)
    _need(not path.is_absolute() and path.as_posix() == text and path.parts
          and ".." not in path.parts and "\\" not in text and "\x00" not in text,
          "wrong_project_path")
    return path


def _identity(info: os.stat_result, mode: int) -> tuple[int, ...]:
    _need(stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == mode
          and info.st_uid == os.getuid() and info.st_nlink == 1, "regular_file_mode")
    return (info.st_dev, info.st_ino, info.st_mode, info.st_uid, info.st_nlink,
            info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def _pin(value: Any, path: str, digest: str | None = None, size: int | None = None) -> dict:
    _keys(value, "path sha256 bytes mtime_ns")
    _need(value["path"] == path, "pin_path")
    _relative(value["path"])
    _digest(value["sha256"])
    _int(value["bytes"], 1, 64 * 1024 * 1024)
    _int(value["mtime_ns"])
    if digest is not None:
        _need(value["sha256"] == digest and value["bytes"] == size, "frozen_pin_drift")
    return value


class _Files:
    """No-symlink, nonblocking regular-file reads, with immutable identity guards."""

    def __init__(self) -> None:
        self.records: dict[str, tuple[int, tuple[int, ...], str]] = {}

    def read(self, relative: str, mode: int, bound: int, pin: dict | None = None,
             *, keep: bool = True) -> bytes:
        path = _relative(relative)
        with ExitStack() as stack:
            fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
            stack.callback(os.close, fd)
            for component in (PROJECT / path.as_posix()).parent.parts[1:]:
                fd = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
                stack.callback(os.close, fd)
                info = os.fstat(fd)
                _need(stat.S_ISDIR(info.st_mode) and not info.st_mode & 0o022, "directory_mode")
            parent = fd
            fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
            stack.callback(os.close, fd)
            before = _identity(os.fstat(fd), mode)
            _need(0 < before[5] <= bound, "file_size_bound")
            if pin is not None:
                _need(before[5] == pin["bytes"] and before[6] == pin["mtime_ns"], "file_size_or_ns")
            digest, blocks, offset = hashlib.sha256(), [], 0
            while offset < before[5]:
                block = os.pread(fd, min(1024 * 1024, before[5] - offset), offset)
                _need(bool(block), "short_file_read")
                offset += len(block)
                digest.update(block)
                if keep:
                    blocks.append(block)
            _need(os.pread(fd, 1, offset) == b"", "file_grew")
            after = _identity(os.fstat(fd), mode)
            named = _identity(os.stat(path.name, dir_fd=parent, follow_symlinks=False), mode)
            actual_sha = digest.hexdigest()
            _need(before == after == named, "file_identity_drift")
            if pin is not None:
                _need(actual_sha == pin["sha256"], "file_hash_drift")
            record = (mode, before, actual_sha)
            if relative in self.records:
                _need(self.records[relative] == record, "reopened_file_drift")
            else:
                self.records[relative] = record
            return b"".join(blocks) if keep else b""

    def verify(self) -> None:
        for path, (mode, identity, digest) in tuple(self.records.items()):
            self.read(path, mode, identity[5],
                      {"path": path, "bytes": identity[5], "mtime_ns": identity[6], "sha256": digest},
                      keep=False)


@dataclass(frozen=True)
class PlateCard:
    card_index: int
    opaque_id: str
    sample_id: str
    group_id: str
    status: str
    reason: str
    input: Any | None
    values: Any | None
    valid: Any | None
    valid_pixels: Any | None
    transform: dict | None
    geometry_body_canonical: bytes
    coverage_body_canonical: bytes
    provenance_canonical: bytes


def _approval(files: _Files, approval_path: str | Path) -> tuple[dict, dict[str, bytes], str]:
    supplied = Path(approval_path)
    _need(supplied in {Path(APPROVAL), PROJECT / APPROVAL}
          and Path(__file__).absolute() == PROJECT / SOURCE, "fixed_entry_paths")
    raw = files.read(APPROVAL, 0o600, 64 * 1024)
    value = _json(raw)
    _keys(value, "schema status revision project_root contract adapter_source inputs phase_flags")
    _need(value["schema"] == "EITS_NEXT_PLATE_LOCALIZATION_ADAPTER_APPROVAL_1"
          and value["status"] == "ADAPTER_ONLY_APPROVED" and value["revision"] == "M1C12T1"
          and value["project_root"] == str(PROJECT), "approval_schema")
    _keys(value["contract"], "path offset bytes sha256")
    _need(_same(value["contract"], CONTRACT), "contract_pin")
    _keys(value["phase_flags"], tuple(FLAGS))
    _need(_same(value["phase_flags"], FLAGS), "phase_authorization")
    source_pin = _pin(value["adapter_source"], SOURCE)
    _need(source_pin["bytes"] <= 128 * 1024, "adapter_source_bound")
    files.read(SOURCE, 0o644, 128 * 1024, source_pin, keep=False)
    _keys(value["inputs"], tuple(INPUTS))
    _need(tuple(value["inputs"]) == tuple(INPUTS), "input_member_order")
    document = _read_document_resource(files)
    for span in (CONTRACT, GUIDE):
        start, length = span["offset"], span["bytes"]
        _need(_hash(document[start:start + length]) == span["sha256"]
              and len(document[start:start + length]) == length, "document_span_drift")
    retained = {"session", "journal", "terminal", "cohort", "manual_config", "summary",
                "graph_config", "preprocessing_config", "model_training_config"}
    inputs = {}
    for name, (path, digest, size, mode) in INPUTS.items():
        pin = _pin(value["inputs"][name], path, digest, size)
        inputs[name] = files.read(path, mode, size, pin, keep=name in retained)
    return value, inputs, _hash(raw)


def _six_pins() -> dict:
    return {"cohort_sha256": INPUTS["cohort"][1], "config_sha256": INPUTS["manual_config"][1],
            "guide_span_sha256": GUIDE["sha256"], "internal_train_sha256": INPUTS["internal_train"][1],
            "inventory_sha256": INPUTS["inventory"][1], "server_sha256": INPUTS["manual_server"][1]}


def _cohort_and_config(raw: dict[str, bytes]) -> tuple[list[dict], dict]:
    cohort, config = _json(raw["cohort"]), _json(raw["manual_config"])
    _keys(config, "schema session_id port reviewer operator_tool cohort_path cohort_sha256 server_sha256 guide_path guide_offset guide_bytes guide_sha256 output_dir image_orientation_policy")
    expected = {"schema": "EITS_NEXT_MANUAL_PLATE_GEOMETRY_CONFIG_1", "session_id": SESSION_ID,
                "port": 8423, "reviewer": "fresh_m1c12_manual", "operator_tool": "mcp__cua_repl",
                "cohort_path": INPUTS["cohort"][0], "cohort_sha256": INPUTS["cohort"][1],
                "server_sha256": INPUTS["manual_server"][1], "guide_path": DOCUMENT,
                "guide_offset": GUIDE["offset"], "guide_bytes": GUIDE["bytes"],
                "guide_sha256": GUIDE["sha256"], "output_dir": SESSION_DIR,
                "image_orientation_policy": "absent_only_no_transform"}
    _need(_same(config, expected), "manual_config_identity")
    _keys(cohort, "UI_activated adapter_authorized caps cards guide human_reviewed independent_gold input_pins phase_order public_guide purpose revision schema selection semantic_labels_generated source_image_bytes status training_approval upstream_label_bytes")
    _need(cohort["schema"] == "EITS_NEXT_MANUAL_PLATE_GEOMETRY_COHORT_1"
          and cohort["revision"] == "M1C12G" and _same(cohort["guide"], GUIDE)
          and _same(cohort["caps"], CAPS)
          and cohort["status"] == "FROZEN_METADATA_AWAITING_CONTRACT_AND_SOURCE_REVIEW"
          and cohort["purpose"] == "manual vehicleROI/plate geometry and selectedROI coverage prerequisite only",
          "cohort_schema")
    for name in ("UI_activated", "adapter_authorized", "human_reviewed", "independent_gold",
                 "semantic_labels_generated", "training_approval"):
        _need(cohort[name] is False, "cohort_historical_flags")
    _need(_same(cohort["phase_order"], ["GEOMETRY", "GEOMETRY_FROZEN", "COVERAGE", "COMPLETE_FROZEN"]), "cohort_phases")
    _need(_same(cohort["input_pins"], [{"path": INPUTS[n][0], "sha256": INPUTS[n][1], "bytes": INPUTS[n][2]}
                                      for n in ("internal_train", "inventory")]), "cohort_source_pins")
    _keys(cohort["selection"], "candidate_components candidate_rows component_independence_proven recipe")
    _need(_same(cohort["selection"], {"candidate_components": 2869, "candidate_rows": 3084,
          "component_independence_proven": False,
          "recipe": "vn_plate_roboflow_v2 internal_train; min sample_id per sorted candidate_component; first8; no labels/outcomes/refill"}), "selection_recipe")
    _keys(cohort["public_guide"], "sha256 text")
    _need(_hash(_text(cohort["public_guide"]["text"], 12000).encode("utf-8"))
          == cohort["public_guide"]["sha256"] == "89cdaf710637220b3ecef126a14d4feadd58ab455d55d4fa2b84de74004372da", "public_guide")
    cards = cohort["cards"]
    _need(type(cards) is list and len(cards) == 8, "cohort_card_count")
    groups = []
    for i, card in enumerate(cards):
        _keys(card, "group_id image independent_gold opaque_id rights_ref role sample_id source source_license_key split_is_provisional training_permitted upstream_label_identity")
        _need(card["sample_id"] == SAMPLES[i] and card["opaque_id"] == f"plate-geometry-{i + 1:02d}"
              and card["role"] == "internal_train" and card["source"] == "staged_local_source_v1"
              and card["source_license_key"] == "vn_plate_roboflow_v2"
              and card["split_is_provisional"] is True and card["training_permitted"] is False
              and card["independent_gold"] is False, "card_identity", i)
        _need(type(card["group_id"]) is str and re.fullmatch(r"candidate_component:[0-9a-f]{24}", card["group_id"]) is not None, "group_identity", i)
        groups.append(card["group_id"])
        _keys(card["rights_ref"], "claim_only inventory_path inventory_sha256 source_license_key")
        _need(_same(card["rights_ref"], {"claim_only": True, "inventory_path": INPUTS["inventory"][0],
                    "inventory_sha256": INPUTS["inventory"][1], "source_license_key": "vn_plate_roboflow_v2"}), "rights_reference", i)
        image, label = card["image"], card["upstream_label_identity"]
        _keys(image, "EXIF_orientation bytes format height mode mtime_ns orientation_policy path sha256 width")
        _keys(label, "bytes exposed_in_UI mtime_ns path payload_values_projected sha256")
        for identity, directory, suffix in ((image, "images", ".jpg"), (label, "labels", ".txt")):
            digest = _digest(identity["sha256"])
            path = "data/curated/development_v1/local/plate/" + directory + "/" + digest + suffix
            _need(identity["path"] == path, "original_file_path", i)
            _pin({key: identity[key] for key in ("path", "sha256", "bytes", "mtime_ns")}, path)
        _int(image["width"], 1, 8192)
        _int(image["height"], 1, 8192)
        _need(image["format"] == "JPEG" and image["mode"] == "RGB"
              and image["EXIF_orientation"] is None and image["orientation_policy"] == "absent_only_no_transform"
              and label["exposed_in_UI"] is False and label["payload_values_projected"] is False,
              "original_metadata", i)
    _need(groups == sorted(groups) and len(set(groups)) == 8, "cohort_groups")
    _need(sum(c["image"]["bytes"] for c in cards) == cohort["source_image_bytes"] == 239795
          and sum(c["upstream_label_identity"]["bytes"] for c in cards) == cohort["upstream_label_bytes"] == 368,
          "cohort_byte_totals")
    return cards, config


def _request_base(request: dict, card: dict, seen: set[str]) -> None:
    identity = _text(request["request_id"], 36)
    _need(str(UUID(identity)) == identity and identity not in seen, "request_uuid")
    seen.add(identity)
    _need(request["opaque_id"] == card["opaque_id"] and request["displayed"] is True, "request_identity")
    _digest(request["nonce"])
    _int(request["elapsed_ms"])
    _text(request["note"])


def _bbox(value: Any, width: int, height: int) -> list[int]:
    _need(type(value) is list and len(value) == 4, "bbox_shape")
    for index, bound in enumerate((width, height, width, height)):
        _int(value[index], 0, bound)
    _need(value[0] < value[2] and value[1] < value[3], "bbox_extent")
    return value


def _contained(inner: list, outer: list) -> bool:
    return outer[0] <= inner[0] < inner[2] <= outer[2] and outer[1] <= inner[1] < inner[3] <= outer[3]


def _positive_intersection(left: list, right: list) -> bool:
    return max(left[0], right[0]) < min(left[2], right[2]) and max(left[1], right[1]) < min(left[3], right[3])


def _geometry(request: dict, card: dict, seen: set[str]) -> None:
    _keys(request, "request_id opaque_id nonce displayed vehicle_roi plates ignore_regions disposition note elapsed_ms")
    _request_base(request, card, seen)
    width, height = card["image"]["width"], card["image"]["height"]
    vehicle = request["vehicle_roi"]
    _need(request["disposition"] in {"recorded", "no_vehicle_context", "vehicle_ambiguous", "budget_cutoff"}, "geometry_disposition")
    if vehicle is not None:
        _keys(vehicle, "vehicle_id bbox visibility note")
        _need(vehicle["vehicle_id"] == "vehicle-1" and vehicle["visibility"] in {"full_visible", "partial_visible", "ambiguous"}, "vehicle_fields")
        _bbox(vehicle["bbox"], width, height)
        _text(vehicle["note"])
    plates, ignores = request["plates"], request["ignore_regions"]
    _need(type(plates) is list and len(plates) <= 2 and type(ignores) is list and len(ignores) <= 8, "geometry_caps")
    _need(vehicle is not None or (not plates and not ignores), "geometry_without_roi")
    if request["disposition"] == "recorded":
        _need(vehicle is not None and vehicle["visibility"] in {"full_visible", "partial_visible"}, "recorded_vehicle")
    if request["disposition"] == "no_vehicle_context":
        _need(vehicle is None and not plates and not ignores, "no_vehicle_fields")
    ids = set()
    for plate in plates:
        _keys(plate, "plate_id bbox bbox_extent parent_vehicle_id association_status association_reason corner_status corners corner_reason note")
        _need(plate["plate_id"] in {"plate-1", "plate-2"} and plate["plate_id"] not in ids, "plate_ids")
        ids.add(plate["plate_id"])
        box = _bbox(plate["bbox"], width, height)
        _need(_positive_intersection(box, vehicle["bbox"]), "plate_roi_intersection")
        _need(plate["bbox_extent"] in {"complete_outer_plate", "visible_part_only", "ambiguous"}, "plate_bbox_kind")
        if plate["association_status"] == "confirmed":
            _need(plate["parent_vehicle_id"] == "vehicle-1" and plate["association_reason"] == "not_applicable", "confirmed_parent")
        else:
            _need(plate["association_status"] == "unknown" and plate["parent_vehicle_id"] is None
                  and plate["association_reason"] in {"ambiguous_vehicle", "occlusion", "insufficient_context", "other_vehicle", "budget_cutoff", "unknown"}, "unknown_parent")
        _text(plate["note"])
        if plate["corner_status"] == "observed":
            points = plate["corners"]
            _need(plate["bbox_extent"] == "complete_outer_plate" and plate["corner_reason"] == "not_applicable"
                  and type(points) is list and len(points) == 4, "observed_corner_fields")
            for point in points:
                _need(type(point) is list and len(point) == 2, "point_shape")
                _int(point[0], box[0], box[2])
                _int(point[1], box[1], box[3])
            _need(len({tuple(p) for p in points}) == 4 and points[0] == min(points, key=lambda p: (p[1], p[0])), "corner_order")
            for j in range(4):
                a, b, c = points[j], points[(j + 1) % 4], points[(j + 2) % 4]
                _need((b[0] - a[0]) * (c[1] - b[1]) - (b[1] - a[1]) * (c[0] - b[0]) > 0, "corner_convexity")
        else:
            _need(plate["corner_status"] == "unavailable" and plate["corners"] is None
                  and plate["corner_reason"] in {"blur", "occlusion", "partial_plate", "too_small", "ambiguous_border", "other"}, "unavailable_corners")
    ids = set()
    for ignore in ignores:
        _keys(ignore, "ignore_id bbox reason note")
        _need(type(ignore["ignore_id"]) is str and re.fullmatch(r"ignore-[1-8]", ignore["ignore_id"]) is not None
              and ignore["ignore_id"] not in ids, "ignore_ids")
        ids.add(ignore["ignore_id"])
        _need(_positive_intersection(_bbox(ignore["bbox"], width, height), vehicle["bbox"]), "ignore_roi_intersection")
        _need(ignore["reason"] in {"unselected_vehicle", "ambiguous_candidate", "occlusion", "unreviewed_region", "budget_cutoff", "other"}, "ignore_reason")
        _text(ignore["note"])


def _coverage(request: dict, geometry: dict, card: dict, digest: str, seen: set[str]) -> None:
    _keys(request, "request_id opaque_id nonce displayed geometry_record_sha256 coverage negative_authorization outcome reason note elapsed_ms")
    _request_base(request, card, seen)
    _need(request["geometry_record_sha256"] == digest, "coverage_geometry_digest")
    _need(request["coverage"] in {"complete", "partial", "unknown"}
          and request["negative_authorization"] in {"reviewed_background", "withheld"}
          and request["outcome"] in {"consistent", "needs_rework"}
          and request["reason"] in {"not_applicable", "missing_vehicle", "ambiguous_geometry", "partial_inspection", "budget_cutoff", "unresolved_parent", "other"}, "coverage_fields")
    if request["outcome"] == "needs_rework":
        _need(request["coverage"] == "unknown" and request["negative_authorization"] == "withheld"
              and bool(request["note"].strip()), "rework_fields")
    if request["reason"] == "other":
        _need(bool(request["note"].strip()), "other_reason_note")
    if geometry["vehicle_roi"] is None:
        reason = {"no_vehicle_context": "missing_vehicle", "vehicle_ambiguous": "ambiguous_geometry", "budget_cutoff": "budget_cutoff"}.get(geometry["disposition"])
        _need(request["coverage"] == "unknown" and request["negative_authorization"] == "withheld"
              and request["reason"] == reason, "coverage_without_roi")
    if request["negative_authorization"] == "reviewed_background":
        _need(geometry["disposition"] == "recorded" and geometry["vehicle_roi"] is not None
              and geometry["vehicle_roi"]["visibility"] in {"full_visible", "partial_visible"}
              and request["coverage"] == "complete" and request["outcome"] == "consistent"
              and request["reason"] == "not_applicable"
              and all(p["association_status"] == "confirmed" and p["bbox_extent"] == "complete_outer_plate"
                      for p in geometry["plates"]), "background_authorization")


def _provenance(value: dict, card: dict, config: dict) -> None:
    _keys(value, "reviewer operator_tool agent_manual_through_UI human_reviewed independent_gold received_utc cohort_card pins")
    _need(value["reviewer"] == config["reviewer"] and value["operator_tool"] == config["operator_tool"]
          and value["agent_manual_through_UI"] is True and value["human_reviewed"] is False
          and value["independent_gold"] is False and _same(value["cohort_card"], card)
          and _same(value["pins"], _six_pins()), "journal_provenance")
    _utc(value["received_utc"])


def _journal(raw: bytes, cards: list[dict], config: dict) -> tuple[list[dict], list[dict], list[str], list[str]]:
    lines = raw.splitlines(keepends=True)
    _need(len(lines) == 18 and raw.count(b"\n") == 18, "journal_row_count")
    rows = [_json(line) for line in lines]
    _need(all(_canonical(row) == line for row, line in zip(rows, lines)), "journal_not_canonical")
    geometry, coverage, gd, cd, seen = [], [], [], [], set()
    for i in range(8):
        row = rows[i]
        _keys(row, "kind body geometry_record_sha256")
        body = row["body"]
        _keys(body, "schema session_id card_index request provenance")
        _need(row["kind"] == "GEOMETRY" and body["schema"] == "EITS_NEXT_MANUAL_PLATE_GEOMETRY_RECORD_1"
              and body["session_id"] == SESSION_ID and _int(body["card_index"], 0, 7) == i, "geometry_row_order")
        _geometry(body["request"], cards[i], seen)
        _provenance(body["provenance"], cards[i], config)
        digest = _hash(_canonical(body))
        _need(row["geometry_record_sha256"] == digest, "geometry_body_digest")
        geometry.append(body)
        gd.append(digest)
    _need(_hash(_canonical(geometry)) == FROZEN_F, "geometry_freeze_digest")
    expected = {"schema": "EITS_NEXT_MANUAL_PLATE_GEOMETRY_FREEZE_1", "kind": "GEOMETRY_FROZEN",
                "session_id": SESSION_ID, "count": 8,
                "ordered_records": [{"opaque_id": cards[i]["opaque_id"], "geometry_record_sha256": gd[i]} for i in range(8)],
                "geometry_freeze_sha256": FROZEN_F}
    _need(_same(rows[8], expected), "geometry_freeze_row")
    for i in range(8):
        row = rows[i + 9]
        _keys(row, "kind body coverage_record_sha256")
        body = row["body"]
        _keys(body, "schema session_id card_index geometry_freeze_sha256 request provenance")
        _need(row["kind"] == "COVERAGE" and body["schema"] == "EITS_NEXT_MANUAL_PLATE_COVERAGE_RECORD_1"
              and body["session_id"] == SESSION_ID and _int(body["card_index"], 0, 7) == i
              and body["geometry_freeze_sha256"] == FROZEN_F, "coverage_row_order")
        _coverage(body["request"], geometry[i]["request"], cards[i], gd[i], seen)
        _provenance(body["provenance"], cards[i], config)
        digest = _hash(_canonical(body))
        _need(row["coverage_record_sha256"] == digest, "coverage_body_digest")
        coverage.append(body)
        cd.append(digest)
    _need(len(seen) == 16 and _hash(_canonical({"geometry_freeze_sha256": FROZEN_F,
                                             "coverage_records": coverage})) == FROZEN_T, "complete_freeze_digest")
    expected = {"schema": "EITS_NEXT_MANUAL_PLATE_COMPLETE_FREEZE_1", "kind": "COMPLETE_FROZEN",
                "session_id": SESSION_ID, "count": 8, "geometry_freeze_sha256": FROZEN_F,
                "ordered_records": [{"opaque_id": cards[i]["opaque_id"], "coverage_record_sha256": cd[i]} for i in range(8)],
                "complete_freeze_sha256": FROZEN_T}
    _need(_same(rows[17], expected), "complete_freeze_row")
    return geometry, coverage, gd, cd


def _closed_metadata(raw: dict[str, bytes], approval: dict, cards: list[dict], config: dict,
                     geometry: list[dict], coverage: list[dict], gd: list[str], cd: list[str]) -> None:
    session, terminal, summary = (_json(raw[name]) for name in ("session", "terminal", "summary"))
    _keys(session, "caps created_utc fresh_only_no_resume human_reviewed independent_gold operator_tool pins reviewer schema session_id training_authorized")
    _need(session["schema"] == "EITS_NEXT_MANUAL_PLATE_GEOMETRY_SESSION_1" and session["session_id"] == SESSION_ID
          and session["reviewer"] == config["reviewer"] and session["operator_tool"] == config["operator_tool"]
          and _same(session["caps"], CAPS) and _same(session["pins"], _six_pins())
          and session["fresh_only_no_resume"] is True and session["human_reviewed"] is False
          and session["independent_gold"] is False and session["training_authorized"] is False, "session_metadata")
    _utc(session["created_utc"])
    _keys(terminal, "actual_journal_bytes actual_journal_sha256 complete complete_freeze_sha256 coverage_cards failed geometry_cards geometry_freeze_sha256 human_reviewed independent_gold phase pins schema session_id stopped_utc tracked_journal_sha256 training_authorized")
    _need(terminal["schema"] == "EITS_NEXT_MANUAL_PLATE_GEOMETRY_TERMINAL_1" and terminal["session_id"] == SESSION_ID
          and terminal["complete"] is True and terminal["failed"] is False and terminal["phase"] == "COMPLETE_FROZEN"
          and _same(terminal["geometry_cards"], 8) and _same(terminal["coverage_cards"], 8)
          and _same(terminal["actual_journal_bytes"], len(raw["journal"]))
          and terminal["actual_journal_sha256"] == terminal["tracked_journal_sha256"] == _hash(raw["journal"])
          and terminal["geometry_freeze_sha256"] == FROZEN_F and terminal["complete_freeze_sha256"] == FROZEN_T
          and _same(terminal["pins"], _six_pins()) and terminal["human_reviewed"] is False
          and terminal["independent_gold"] is False and terminal["training_authorized"] is False, "terminal_metadata")
    _utc(terminal["stopped_utc"])
    _keys(summary, "schema status session_id provenance artifacts input_pins guide_span geometry_freeze_sha256 complete_freeze_sha256 counts timing card_ledger independent_metadata_review disposition")
    _need(summary["schema"] == "EITS_NEXT_MANUAL_PLATE_GEOMETRY_SUMMARY_1" and summary["status"] == "CLOSED_METADATA_REVIEWED"
          and summary["session_id"] == SESSION_ID and summary["geometry_freeze_sha256"] == FROZEN_F
          and summary["complete_freeze_sha256"] == FROZEN_T and _same(summary["input_pins"], _six_pins())
          and _same(summary["guide_span"], GUIDE), "summary_identity")
    _need(_same(summary["artifacts"], [approval["inputs"][name] for name in ("session", "journal", "terminal")]), "summary_artifact_pins")
    _need(_same(summary["provenance"], {"agent_manual_through_UI": True, "operator_tool": config["operator_tool"],
          "reviewer": config["reviewer"], "human_reviewed": False, "independent_gold": False, "role": "internal_train",
          "split_is_provisional": True, "license_status": "recorded_source_claim_only", "training_authorized": False}), "summary_provenance")
    ledger = []
    for i, card in enumerate(cards):
        g, c = geometry[i]["request"], coverage[i]["request"]
        ledger.append({"card_index": i, "opaque_id": card["opaque_id"], "sample_id": card["sample_id"],
            "group_id": card["group_id"], "role": card["role"], "geometry_record_sha256": gd[i],
            "coverage_record_sha256": cd[i], "geometry_disposition": g["disposition"],
            "vehicle_roi_count": int(g["vehicle_roi"] is not None), "plate_count": len(g["plates"]),
            "observed_quad_count": sum(p["corner_status"] == "observed" for p in g["plates"]),
            "unavailable_corner_count": sum(p["corner_status"] == "unavailable" for p in g["plates"]),
            "ignore_count": len(g["ignore_regions"]), "coverage": c["coverage"],
            "negative_authorization": c["negative_authorization"], "review_outcome": c["outcome"],
            "review_reason": c["reason"], "geometry_client_elapsed_ms": g["elapsed_ms"],
            "coverage_client_elapsed_ms": c["elapsed_ms"]})
    _need(_same(summary["card_ledger"], ledger), "summary_card_ledger")
    counts = {"fixed_cards": 8, "geometry_submissions": 8, "coverage_submissions": 8,
              "semantic_submissions": 16, "auxiliary_rows": 2}
    for result, source in (("vehicle_ROIs", "vehicle_roi_count"), ("plates", "plate_count"),
                           ("observed_quads", "observed_quad_count"), ("unavailable_corners", "unavailable_corner_count"),
                           ("ignore_regions", "ignore_count")):
        counts[result] = sum(row[source] for row in ledger)
    for result, source, value in (("complete_coverage", "coverage", "complete"), ("partial_coverage", "coverage", "partial"),
         ("unknown_coverage", "coverage", "unknown"), ("reviewed_background", "negative_authorization", "reviewed_background"),
         ("withheld_negatives", "negative_authorization", "withheld"), ("consistent", "review_outcome", "consistent"),
         ("needs_rework", "review_outcome", "needs_rework")):
        counts[result] = sum(row[source] == value for row in ledger)
    _need(_same(summary["counts"], counts), "summary_counts")
    gt, ct = sum(r["geometry_client_elapsed_ms"] for r in ledger), sum(r["coverage_client_elapsed_ms"] for r in ledger)
    _need(_same(summary["timing"], {"geometry_client_elapsed_ms": gt, "coverage_client_elapsed_ms": ct,
          "total_client_elapsed_ms": gt + ct, "interpretation": "client reported image-load to submission elapsed; not independent manual work time"}), "summary_timing")
    _need(_same(summary["independent_metadata_review"], {"reviewer": "native_flow_audit", "result": "ACCEPT_CLOSED_METADATA_ONLY",
          "canonical_rows_and_hash_chain_verified": True, "image_and_upstream_label_files_rehashed": 16,
          "pixels_and_upstream_label_values_reviewed": False, "semantic_annotation_accuracy_verified": False,
          "input_pins_unchanged": True, "all_read_holds_released": True}), "summary_review_scope")
    _need(_same(summary["disposition"], {"adapter_contract": "SPEC_OPEN_NOT_ACTIVATED", "optimizer": "NOT_ACTIVATED",
          "channel9_readability_targets": "NOT_ANNOTATED", "image_negative_claim": False, "missing_corners_are_not_quads": True,
          "zero_plate_partial_or_unknown_are_not_negatives": True, "all_eight_outcomes_retained": True,
          "ignore_crossings_retained_in_original_coordinates": True, "product_quality_or_DV_or_board_claim": False}), "summary_disposition")


def _current_api_metadata(raw: dict[str, bytes]) -> None:
    graph = _json(raw["graph_config"], allow_float=True)
    _need(graph["revision"] == "R6-ANALYTIC-P2", "graph_revision")
    plate = [g for g in graph["graphs"] if g["id"] == "plate_roi128x192"]
    _need(len(plate) == 1, "plate_graph_identity")
    plate = plate[0]
    channels = ["plate_heatmap", "corner1_dx", "corner1_dy", "corner2_dx", "corner2_dy",
                "corner3_dx", "corner3_dy", "corner4_dx", "corner4_dy", "readability"]
    _need(_same(plate["input"]["shape_chw"], [3, 128, 192]) and len(plate["outputs"]) == 1
          and plate["outputs"][0]["id"] == "corners" and _same(plate["outputs"][0]["shape_chw"], [10, 16, 24])
          and _same(plate["outputs"][0]["channels"], channels)
          and plate["layers"][-1]["activation"] == "none" and plate["layers"][-1]["requant"] is False,
          "plate_linear_head")
    preprocess = _json(raw["preprocessing_config"])
    _need(preprocess["schema"] == "EITS_NEXT_PREPROCESS_1" and preprocess["revision"] == "P0"
          and _same(preprocess["graphs"]["plate_roi128x192"], {"target_hw": [128, 192], "channels": 3, "color": "RGB"}), "preprocess_metadata")
    training = _json(raw["model_training_config"], allow_float=True)
    _need(training["numeric_mode"] == "FP32_BASELINE" and training["batch_norm"] is False
          and training["approval_gates"]["training_authorized"] is False
          and training["approval_gates"]["production_export_authorized"] is False, "training_gate_metadata")


def _transform(card: dict, geometry: dict, index: int) -> dict | None:
    vehicle = geometry["vehicle_roi"]
    if vehicle is None:
        _need(RESIZE[index] is None, "unexpected_null_roi", index)
        return None
    x1, y1, x2, y2 = vehicle["bbox"]
    cw, ch = x2 - x1, y2 - y1
    if 192 * ch <= 128 * cw:
        rw, rh = 192, (2 * ch * 192 + cw) // (2 * cw)
    else:
        rw, rh = (2 * cw * 128 + ch) // (2 * ch), 128
    _need(1 <= rw <= 192 and 1 <= rh <= 128, "rounded_crop_dimension", index)
    left, top = (192 - rw) // 2, (128 - rh) // 2
    right, bottom = 192 - rw - left, 128 - rh - top
    _need((rw, rh, left, right) == RESIZE[index], "fixed_transform_mismatch", index)
    return {"encoding": ENCODING, "coordinate_space": "RAW_SELECTED_VEHICLE_ROI",
            "original_roi": list(vehicle["bbox"]), "raw_wh": [card["image"]["width"], card["image"]["height"]],
            "source_wh": [cw, ch], "resized_wh": [rw, rh], "target_hw": [128, 192],
            "padding_tblr": [top, bottom, left, right], "scale_x_rational": [rw, cw],
            "scale_y_rational": [rh, ch], "offset_units": "SIGNED_GRID_UNITS_STRIDE8",
            "production_coordinate_approval": False}


def _edge(point: list | tuple, transform: dict) -> tuple[Fraction, Fraction]:
    roi, (cw, ch), (rw, rh) = transform["original_roi"], transform["source_wh"], transform["resized_wh"]
    top, _, left, _ = transform["padding_tblr"]
    return Fraction(left) + Fraction(point[0] - roi[0]) * rw / cw, Fraction(top) + Fraction(point[1] - roi[1]) * rh / ch


def _closed_disjoint(footprint: tuple[Fraction, ...], rectangle: list[int]) -> bool:
    return (footprint[2] < rectangle[0] or footprint[0] > rectangle[2]
            or footprint[3] < rectangle[1] or footprint[1] > rectangle[3])


def _plan_targets(geometry: dict, coverage: dict, transform: dict | None, index: int) -> tuple[str, str, list, list]:
    if index == 4:
        _need(geometry["vehicle_roi"] is None and not geometry["plates"]
              and coverage["coverage"] == "unknown" and coverage["outcome"] == "needs_rework"
              and coverage["negative_authorization"] == "withheld", "fixed_rework_outcome", index)
        return "HELD_REWORK_NO_ROI", "unknown_needs_rework_missing_selected_roi", [], []
    _need(transform is not None and geometry["disposition"] == "recorded", "target_vehicle", index)
    if index in (3, 5):
        _need(not geometry["plates"] and coverage["coverage"] == "partial"
              and coverage["negative_authorization"] == "withheld" and coverage["outcome"] == "consistent",
              "fixed_zero_supervision_outcome", index)
        return "HELD_ZERO_SUPERVISION", "partial_withheld_no_observed_plate", [], []
    _need(coverage["outcome"] == "consistent", "target_rework", index)
    positives, seen = [], set()
    for plate in geometry["plates"]:
        _need(plate["bbox_extent"] == "complete_outer_plate" and plate["association_status"] == "confirmed"
              and plate["parent_vehicle_id"] == "vehicle-1", "unresolved_plate_target", index)
        box = plate["bbox"]
        _need(_contained(box, transform["original_roi"]), "crossing_plate_crop", index)
        center = (Fraction(box[0] + box[2], 2), Fraction(box[1] + box[3], 2))
        qx, qy = _edge(center, transform)
        col, row = qx.numerator // (qx.denominator * 8), qy.numerator // (qy.denominator * 8)
        _need(0 <= col < 24 and 0 <= row < 16 and (row, col) not in seen, "anchor_range_or_collision", index)
        seen.add((row, col))
        offsets = []
        if plate["corner_status"] == "observed":
            for point in plate["corners"]:
                roi = transform["original_roi"]
                _need(roi[0] <= point[0] <= roi[2] and roi[1] <= point[1] <= roi[3], "crossing_corner_crop", index)
                px, py = _edge(point, transform)
                dx, dy = (px - (8 * col + 4)) / 8, (py - (8 * row + 4)) / 8
                _need(-Fraction(47, 2) <= dx <= Fraction(47, 2)
                      and -Fraction(31, 2) <= dy <= Fraction(31, 2), "corner_offset_range", index)
                offsets.extend((dx, dy))
        positives.append((row, col, tuple(offsets)))
    _need(tuple((p[0], p[1]) for p in positives) == ANCHORS[index]
          and sum(bool(p[2]) for p in positives) == QUADS[index], "fixed_positive_mismatch", index)
    negative = []
    if coverage["negative_authorization"] == "reviewed_background":
        _need(coverage["coverage"] == "complete" and coverage["reason"] == "not_applicable", "target_background_gate", index)
        roi, (cw, ch), (rw, rh) = transform["original_roi"], transform["source_wh"], transform["resized_wh"]
        top, _, left, _ = transform["padding_tblr"]
        exclusions = [p["bbox"] for p in geometry["plates"]] + [r["bbox"] for r in geometry["ignore_regions"]]
        for row in range(16):
            for col in range(24):
                x, y = 8 * col, 8 * row
                if not (left <= x and x + 8 <= left + rw and top <= y and y + 8 <= top + rh):
                    continue
                footprint = (Fraction(roi[0]) + Fraction((x - left) * cw, rw),
                             Fraction(roi[1]) + Fraction((y - top) * ch, rh),
                             Fraction(roi[0]) + Fraction((x + 8 - left) * cw, rw),
                             Fraction(roi[1]) + Fraction((y + 8 - top) * ch, rh))
                if all(_closed_disjoint(footprint, rectangle) for rectangle in exclusions):
                    _need((row, col) not in seen, "positive_negative_conflict", index)
                    negative.append((row, col))
    _need(len(negative) == NEGATIVES[index], "fixed_background_count_mismatch", index)
    return "SUPERVISED_DEVELOPMENT_ONLY", "confirmed_manual_plate_partial_masks", positives, negative


def _materialize(raw: bytes, transform: dict, positives: list, negative: list):
    # Lazy dependency imports occur only after all approvals/metadata/file guards.
    import numpy as np
    from PIL import Image
    import torch

    with Image.open(io.BytesIO(raw)) as image:
        _need(image.format == "JPEG" and image.mode == "RGB" and image.size == tuple(transform["raw_wh"])
              and 274 not in image.getexif(), "decoded_image_metadata")
        image.load()  # No EXIF transpose, ICC conversion or enhancement.
        pixels = np.asarray(image, dtype=np.uint8)
        _need(pixels.shape == (transform["raw_wh"][1], transform["raw_wh"][0], 3), "decoded_rgb_shape")
        x1, y1, x2, y2 = transform["original_roi"]
        crop = pixels[y1:y2, x1:x2].copy()
    cw, ch = transform["source_wh"]
    rw, rh = transform["resized_wh"]
    top, _, left, _ = transform["padding_tblr"]
    _need(crop.shape == (ch, cw, 3), "crop_shape")
    xs = ((2 * np.arange(rw, dtype=np.int64) + 1) * cw) // (2 * rw)
    ys = ((2 * np.arange(rh, dtype=np.int64) + 1) * ch) // (2 * rh)
    _need(bool(((xs >= 0) & (xs < cw)).all()) and bool(((ys >= 0) & (ys < ch)).all()), "sampling_indices")
    canvas = np.full((128, 192, 3), 128, dtype=np.uint8)
    canvas[top:top + rh, left:left + rw] = crop[ys[:, None], xs[None, :]]
    normalized = (canvas.astype(np.float32) - np.float32(128)) / np.float32(128)
    inputs = np.ascontiguousarray(normalized.transpose(2, 0, 1)[None])
    pixels_valid = np.zeros((128, 192), dtype=np.bool_)
    pixels_valid[top:top + rh, left:left + rw] = True
    values = np.zeros((1, 10, 16, 24), dtype=np.float32)
    valid = np.zeros((1, 10, 16, 24), dtype=np.bool_)
    for row, col in negative:
        valid[0, 0, row, col] = True  # Canonical zero is an authorized negative here only.
    for row, col, offsets in positives:
        values[0, 0, row, col], valid[0, 0, row, col] = np.float32(1), True
        if offsets:
            _need(len(offsets) == 8, "offset_count")
            values[0, 1:9, row, col] = [np.float32(float(v)) for v in offsets]
            valid[0, 1:9, row, col] = True
    _need(bool(np.isfinite(inputs).all()) and bool(np.isfinite(values).all())
          and not bool(valid[:, 9].any()) and not bool(values[~valid].any()), "tensor_finiteness_or_false_values")
    _need(int(valid[:, 0].sum()) == len(negative) + len(positives)
          and int(valid[:, 1:9].sum()) == 8 * sum(bool(p[2]) for p in positives), "tensor_mask_counts")
    return tuple(torch.from_numpy(a) for a in (inputs, values, valid, pixels_valid))


def load_approved_plate_cards(approval_path: str | Path = PROJECT / APPROVAL) -> tuple[tuple[PlateCard, ...], tuple[dict, ...]]:
    """Return (eight cards, eight ledger rows), or structured HOLD with no result.

    Fixed approval only. Supervised tensors are CPU FP32 [1,3,128,192] and
    FP32/bool [1,10,16,24]; valid_pixels is bool [128,192]. Held input/values/
    valid/valid_pixels are all None. No optimizer/model/quality permission is
    conveyed by a returned record. Canonical provenance bodies are immutable
    bytes; returned tensors and transform/ledger containers are caller-owned.
    """
    try:
        files = _Files()
        approval, raw, approval_sha = _approval(files, approval_path)
        cards, config = _cohort_and_config(raw)
        geometry, coverage, gd, cd = _journal(raw["journal"], cards, config)
        _closed_metadata(raw, approval, cards, config, geometry, coverage, gd, cd)
        _current_api_metadata(raw)
        plans, image_bytes = [], []
        # Validate every plan and all16 original file identities before ANY crop.
        for i, card in enumerate(cards):
            g, c = geometry[i]["request"], coverage[i]["request"]
            transform = _transform(card, g, i)
            status, reason, positive, negative = _plan_targets(g, c, transform, i)
            plans.append((transform, status, reason, positive, negative))
            image, label = card["image"], card["upstream_label_identity"]
            for identity in (image, label):
                pin = {key: identity[key] for key in ("path", "sha256", "bytes", "mtime_ns")}
                content = files.read(identity["path"], 0o644, identity["bytes"], pin,
                                     keep=identity is image and bool(positive or negative))
                if identity is image:
                    image_bytes.append(content)
        _need(sum(len(p[3]) for p in plans) == 5 and sum(len(p[4]) for p in plans) == 816
              and sum(sum(bool(v[2]) for v in p[3]) for p in plans) == 3, "aggregate_plan_counts")
        files.verify()
        result, ledger = [], []
        for i, card in enumerate(cards):
            transform, status, reason, positive, negative = plans[i]
            tensors = (None, None, None, None)
            if status == "SUPERVISED_DEVELOPMENT_ONLY":
                tensors = _materialize(image_bytes[i], transform, positive, negative)
            else:
                _need(not image_bytes[i] and not positive and not negative, "held_tensor_admission", i)
            provenance = {"approval_sha256": approval_sha, "adapter_source": approval["adapter_source"],
                          "encoding": ENCODING, "cohort_card": card, "geometry_record_sha256": gd[i],
                          "coverage_record_sha256": cd[i], "geometry_freeze_sha256": FROZEN_F,
                          "complete_freeze_sha256": FROZEN_T, "pins": _six_pins(),
                          "agent_manual_through_UI": True, "human_reviewed": False, "independent_gold": False}
            result.append(PlateCard(i, card["opaque_id"], card["sample_id"], card["group_id"], status, reason,
                                   *tensors, transform, _canonical(geometry[i]), _canonical(coverage[i]), _canonical(provenance)))
            ledger.append({"card_index": i, "opaque_id": card["opaque_id"], "sample_id": card["sample_id"],
                           "group_id": card["group_id"], "role": "internal_train", "status": status, "reason": reason,
                           "geometry_record_sha256": gd[i], "coverage_record_sha256": cd[i],
                           "geometry_freeze_sha256": FROZEN_F, "complete_freeze_sha256": FROZEN_T,
                           "coverage": coverage[i]["request"]["coverage"],
                           "negative_authorization": coverage[i]["request"]["negative_authorization"],
                           "review_outcome": coverage[i]["request"]["outcome"],
                           "positive_anchors": [[p[0], p[1]] for p in positive], "CH0_positive": len(positive),
                           "CH0_negative": len(negative), "CH1_to_8_valid": 8 * sum(bool(p[2]) for p in positive),
                           "CH9_valid": 0, "tensor_present": tensors[0] is not None,
                           "transform": _json(_canonical(transform)), "provenance_sha256": _hash(_canonical(provenance)),
                           "optimizer_authorized": False, "quality_qualified": False})
        files.verify()
        _need(len(result) == len(ledger) == 8 and sum(r.input is not None for r in result) == 5,
              "returned_card_counts")
        return tuple(result), tuple(ledger)
    except PlateAdapterHold:
        raise
    except Exception:
        # No writes, retries, partial returns or raw payload/exception leakage.
        raise PlateAdapterHold("dependency_or_input_failure") from None
