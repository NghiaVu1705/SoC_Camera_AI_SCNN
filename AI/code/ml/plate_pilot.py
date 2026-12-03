"""M1C12O2 fixed, approval-gated CPU FP32 plate pipeline pilot.

Public entry: run_fixed_plate_pilot(), with no caller options or import-time run.
Amendment docs/data_models.md [85372:89127], 3755B / 14LF, SHA256
e6868da22137700ddfe221e1ede27a72689b8778a6ccf2f68347363bf7499c28.
The prior guide, target and base optimizer contract remain pinned.
All third-party/project imports are lazy, after fixed input admission. The
adapter retains its optimizer=false provenance; a separate runner approval is
the only optimizer authority. Nothing here qualifies geometry, readability,
quality, generalization, native execution, export or independent gold.

Journal chain: genesis is 64 zero characters. Each body includes schema,
sequence (one-based), pass_index/card_index (zero-based), kind, identity,
status, counters and previous_record_sha256. record_sha256 is SHA256 of the
sorted compact ensure_ascii=True/allow_nan=False UTF-8 BODY without a LF and
without record_sha256. Add that field, canonicalize the complete row, append
one LF and fsync. STEP_INTENT establishes durable intent, not call delivery.

Only journal.jsonl and terminal.json in the exclusive fixed runtime namespace
are written. Partial files are retained, never deleted, retried or repaired.
Guards are point-in-time observations, not an interprocess transaction/CAS.
SIGKILL/host failure cannot guarantee a terminal receipt. This module does not
claim process exit; root records actual tool/process closure separately.
Installed third-party versions/API source pins identify the approved runtime;
they do not attest the bytecode provenance of the whole installed environment.
"""
from __future__ import annotations

from contextlib import ExitStack
import hashlib
import importlib.util
import io
import json
import math
import os
from pathlib import Path, PurePosixPath
import platform
import random
import re
import signal
import stat
import sys
import threading
import time
import zipfile

PROJECT = Path(__file__).resolve().parents[2]
SOURCE = "software/ml/plate_pilot.py"
APPROVAL = "configs/plate_localization_pilot_002.json"
OUTPUT = "runs/ml/plate_localization_pilot_002"

def _read_document_resource(files) -> bytes:
    from software.contract_resources import (SPECIFICATION_PATH, MAX_SPECIFICATION_BYTES,
                                             extract_contract_resource, ContractResourceError)
    container = files.read(SPECIFICATION_PATH, 0o644, MAX_SPECIFICATION_BYTES)
    try:
        document = extract_contract_resource(container, DOCUMENT)
    except ContractResourceError as error:
        raise PlatePilotHold("document_resource_drift") from error
    _need(0 < len(document) <= 1024 * 1024, "document_payload_bound")
    return document

DOCUMENT = "docs/data_models.md"
BASE_CONTRACT = {"path": DOCUMENT, "offset": 74048, "bytes": 11324,
                 "sha256": "4f6a196e5e02498c2061300fc60010a134578dc7ce11087e78d83f12b86988ab"}
CONTRACT = {"path": DOCUMENT, "offset": 85372, "bytes": 3755,
            "sha256": "e6868da22137700ddfe221e1ede27a72689b8778a6ccf2f68347363bf7499c28"}
TARGET_CONTRACT = {"path": DOCUMENT, "offset": 64208, "bytes": 9840,
                   "sha256": "a66249aae1f0f284f52baee25bb2164eaa6a2cf2be61ec37892b521bf9011db4"}
GUIDE = {"path": DOCUMENT, "offset": 47199, "bytes": 17009,
         "sha256": "ea02ac0dd8f2a2e78d800675281fe027d13ae2e49d45b5500c9d74659c1d8bad"}
ADAPTER_SOURCE = {"path": "software/ml/plate_localization.py", "bytes": 52502,
                  "mtime_ns": 1790990549428887638,
                  "sha256": "45fb9184d6f99de005ea4591d3b5a33b39818f4ec1f755343dd08d9066725b96"}
ADAPTER_APPROVAL = {"path": "configs/plate_localization_adapter_001.json", "bytes": 4575,
                    "mtime_ns": 1790991046161787747,
                    "sha256": "c576ca30f10887bde7868b28f0607cb2489ee98ac084338e3cc30c6063ffc289"}
TARGET_RECEIPT = {"path": "runs/ml/plate_localization_adapter_001/target_receipt.json", "bytes": 32270,
                  "mtime_ns": 1790991239379909136,
                  "sha256": "9787526cd0d7052e23f4707208a34420f96562ed38840d98881fed9e66c05a4f"}
TARGET_ARTIFACT = {"path": "runs/ml/plate_localization_adapter_001/targets.npz", "bytes": 222822,
                   "mtime_ns": 1790991239378592138,
                   "sha256": "2592edf7fc8ab848c05669f69fefdbe2e45fd66e453e7f404785e507fd0c8251"}
# These exact input paths/SHA/bytes/modes also constrain the pinned adapter approval.
INPUTS = {
    "session": ("data/curated/manual_plate_geometry_v1/session_001/session.json", "5e790792a63942d7fd0221c8983d4e5b77e25df10c81114ed076e792abd7dcc8", 950, 0o600),
    "journal": ("data/curated/manual_plate_geometry_v1/session_001/journal.jsonl", "e41ad9912f359c3e781a8e32ba49e0d19181f6089f3fad20632656b4a941bb75", 52002, 0o600),
    "terminal": ("data/curated/manual_plate_geometry_v1/session_001/terminal.json", "f261550f8a623b99880d68b30f810baee800c635d8c0f1d7325d47778f97e4fd", 1228, 0o600),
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
ADDITIONAL = {
    "ml_package": ("software/ml/__init__.py", "b71e11cdfc912523adce86c061eb40911acd3f91afa4e86afa6e3b3c281566eb", 383),
    "environment": ("data/manifests/ml_environment.json", "6c1f9c2420d85523a3227eb21ddb0df9444d87c1007e1e590f6ab67ce773b2ca", 668),
    "adamw_source": (".venv/lib/python3.12/site-packages/torch/optim/adamw.py", "3112d8799ef9ab608b855a5708087d5576971463923c41d4a6a227006871f551", 7344),
    "adam_source": (".venv/lib/python3.12/site-packages/torch/optim/adam.py", "46296644b82ae5f2ecae17ee30ce4691f4cc2078a0e478ec2beef10ffbe8018e", 39250),
    "clip_grad_source": (".venv/lib/python3.12/site-packages/torch/nn/utils/clip_grad.py", "534f39d7308c6ab4fa9e5994a177803abe958ce53d5681e66049a9917e0115c1", 11151),
}
ADAPTER_FLAGS = {"adapter_authorized": True, "pixel_decode_authorized": True,
                 "optimizer_authorized": False, "inference_authorized": False,
                 "checkpoint_authorized": False, "export_authorized": False,
                 "validation_test_authorized": False, "independent_gold": False}
FLAGS = {"pipeline_training_authorized": True, "optimizer_authorized": True,
         "adapter_reconstitution_authorized": True, "validation_test_authorized": False,
         "inference_authorized": False, "checkpoint_authorized": False,
         "export_authorized": False, "independent_gold": False}
EXECUTION = {
    "graph_id": "plate_roi128x192", "device": "cpu", "numeric_mode": "FP32", "seed": 1729,
    "threads": 2, "interop_threads": 1, "deterministic_algorithms": True, "passes": 2,
    "card_order": list(range(8)), "scheduled_visits": 16, "expected_updates": 10,
    "loss_weights": {"bce": 1.0, "regression": 1.0, "class": 1.0, "ctc": 1.0},
    "adamw": {"lr": 0.0003, "weight_decay": 0.0001, "betas": [0.9, 0.999], "eps": 1e-8,
              "amsgrad": False, "maximize": False, "foreach": False, "capturable": False,
              "differentiable": False, "fused": False},
    "clip": {"max_norm": 1.0, "norm_type": 2.0, "error_if_nonfinite": True, "foreach": False},
    "runtime_versions": {"python": "3.12.14", "numpy": "2.2.6", "Pillow": "11.3.0", "torch": "2.8.0"},
}
SAMPLES = ("plate:000394", "plate:002796", "plate:000291", "plate:002283",
           "plate:000994", "plate:002307", "plate:001352", "plate:001878")
SUPERVISED = (0, 1, 2, 6, 7)
NEGATIVES = (243, 0, 321, 0, 0, 0, 121, 131)
CORNERS = (8, 0, 8, 0, 0, 0, 8, 0)
STATUSES = tuple("SUPERVISED_DEVELOPMENT_ONLY" if i in SUPERVISED else
                 "HELD_REWORK_NO_ROI" if i == 4 else "HELD_ZERO_SUPERVISION" for i in range(8))
COUNTS = {"cards": 8, "supervised_cards": 5, "held_zero_supervision": 2, "held_rework_no_roi": 1,
          "CH0_positive": 5, "CH0_negative": 816, "CH1_to_8_valid": 24, "CH9_valid": 0}
TENSOR_SPEC = {"input": ([1, 3, 128, 192], "float32", 294912),
               "values": ([1, 10, 16, 24], "float32", 15360),
               "valid": ([1, 10, 16, 24], "bool", 3840),
               "valid_pixels": ([128, 192], "bool", 24576)}
SHA_RE = re.compile(r"[0-9a-f]{64}\Z")
JOURNAL_LIMIT = 1024 * 1024
GENESIS = "0" * 64
DIGEST_SCHEMA = "EITS_NEXT_PARAMETER_DIGEST_1"
CHAIN_ALGORITHM = {"genesis": GENESIS, "sequence_origin": 1, "pass_card_index_origin": 0,
                   "body_excludes": ["record_sha256"], "canonical": "sorted_compact_UTF8_ensure_ascii_true_allow_nan_false_no_LF",
                   "hash": "SHA256_canonical_body", "row": "canonical_full_record_plus_one_LF",
                   "STEP_INTENT_is_call_proof": False}


class PlatePilotHold(ValueError):
    """Bounded structural/numeric failure; never exposes raw input exceptions."""

    def __init__(self, code: str) -> None:
        self.code = code
        super().__init__("M1C12O_HOLD:" + code)


class _Cancellation(BaseException):
    def __init__(self, signum: int) -> None:
        self.signum = signum


def _need(condition: bool, code: str) -> None:
    if not condition:
        raise PlatePilotHold(code)


def _canonical(value) -> bytes:
    return json.dumps(value, sort_keys=True, separators=(",", ":"),
                      ensure_ascii=True, allow_nan=False).encode("utf-8")


def _same(left, right) -> bool:
    return _canonical(left) == _canonical(right)


def _keys(value, names) -> None:
    wanted = set(names.split() if isinstance(names, str) else names)
    _need(type(value) is dict and set(value) == wanted, "object_keys")


def _integer(value, low=0, high=(1 << 63) - 1) -> int:
    _need(type(value) is int and low <= value <= high, "native_integer")
    return value


def _sha(raw: bytes) -> str:
    return hashlib.sha256(raw).hexdigest()


def _digest(value) -> None:
    _need(type(value) is str and SHA_RE.fullmatch(value) is not None, "sha256_type")


def _json(raw: bytes):
    def pairs(items):
        result = {}
        for key, value in items:
            _need(key not in result, "duplicate_json_key")
            result[key] = value
        return result

    def number(text):
        value = float(text)
        _need(math.isfinite(value), "nonfinite_json")
        return value

    def forbidden(_text):
        raise PlatePilotHold("nonfinite_json")

    return json.loads(raw.decode("utf-8", "strict"), object_pairs_hook=pairs,
                      parse_float=number, parse_constant=forbidden)


def _path(relative: str) -> PurePosixPath:
    _need(type(relative) is str and 0 < len(relative) <= 512, "relative_path_type")
    path = PurePosixPath(relative)
    _need(not path.is_absolute() and path.as_posix() == relative and path.parts
          and ".." not in path.parts and "\\" not in relative and "\x00" not in relative,
          "fixed_project_path")
    return path


def _pin(value, path: str, frozen=None, digest=None, size=None) -> dict:
    _keys(value, "path sha256 bytes mtime_ns")
    _need(value["path"] == path, "pin_path")
    _path(path)
    _digest(value["sha256"])
    _integer(value["bytes"], 1, 64 * 1024 * 1024)
    _integer(value["mtime_ns"])
    if frozen is not None:
        _need(_same(value, frozen), "frozen_pin")
    if digest is not None:
        _need(value["sha256"] == digest and value["bytes"] == size, "frozen_hash_bytes")
    return value


def _regular(info, mode: int):
    _need(stat.S_ISREG(info.st_mode) and stat.S_IMODE(info.st_mode) == mode
          and info.st_uid == os.getuid() and info.st_nlink == 1, "regular_file_mode_owner_links")
    return (info.st_dev, info.st_ino, info.st_mode, info.st_uid, info.st_nlink,
            info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def _parent(stack: ExitStack, relative: str) -> tuple[int, str]:
    path = _path(relative)
    fd = os.open("/", os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    stack.callback(os.close, fd)
    for component in (PROJECT / str(path)).parent.parts[1:]:
        fd = os.open(component, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=fd)
        stack.callback(os.close, fd)
        info = os.fstat(fd)
        _need(stat.S_ISDIR(info.st_mode) and not info.st_mode & 0o022, "directory_guard")
    return fd, path.name


class _Files:
    def __init__(self) -> None:
        self.records = {}
        self.verify_calls = 0

    def read(self, path: str, mode: int, bound: int, pin=None, *, keep=True) -> bytes:
        with ExitStack() as stack:
            parent, name = _parent(stack, path)
            fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
            stack.callback(os.close, fd)
            before = _regular(os.fstat(fd), mode)
            _need(0 < before[5] <= bound, "input_byte_bound")
            if pin is not None:
                _need(before[5] == pin["bytes"] and before[6] == pin["mtime_ns"], "input_bytes_ns")
            digest, blocks, offset = hashlib.sha256(), [], 0
            while offset < before[5]:
                block = os.pread(fd, min(1024 * 1024, before[5] - offset), offset)
                _need(bool(block), "short_input_read")
                digest.update(block)
                offset += len(block)
                if keep:
                    blocks.append(block)
            _need(os.pread(fd, 1, offset) == b"", "input_grew")
            named = _regular(os.stat(name, dir_fd=parent, follow_symlinks=False), mode)
            _need(before == _regular(os.fstat(fd), mode) == named, "input_identity_drift")
            actual_sha = digest.hexdigest()
            if pin is not None:
                _need(actual_sha == pin["sha256"], "input_hash_drift")
            record = (mode, before, actual_sha)
            _need(path not in self.records or self.records[path] == record, "reopened_input_drift")
            self.records[path] = record
            return b"".join(blocks) if keep else b""

    def verify(self) -> None:
        for path, (mode, identity, digest) in tuple(self.records.items()):
            self.read(path, mode, identity[5],
                      {"path": path, "bytes": identity[5], "mtime_ns": identity[6], "sha256": digest}, keep=False)
        self.verify_calls += 1

    def pins(self) -> list[dict]:
        return [{"path": path, "bytes": identity[5], "mtime_ns": identity[6], "sha256": digest,
                 "mode": mode, "uid": identity[3], "nlink": identity[4]}
                for path, (mode, identity, digest) in self.records.items()]


def _preflight(files: _Files):
    _need(Path(__file__).absolute() == PROJECT / SOURCE, "fixed_source_location")
    raw_config = files.read(APPROVAL, 0o600, 64 * 1024)
    config = _json(raw_config)
    _keys(config, "schema status revision project_root contract runner_source adapter_approval target_receipt target_artifact additional_inputs execution phase_flags output_dir")
    _need(config["schema"] == "EITS_NEXT_PLATE_LOCALIZATION_PILOT_APPROVAL_1"
          and config["status"] == "BOUNDED_PIPELINE_PILOT_APPROVED" and config["revision"] == "M1C12O2"
          and config["project_root"] == str(PROJECT) and config["output_dir"] == OUTPUT,
          "runner_approval_identity")
    _keys(config["contract"], "path offset bytes sha256")
    _keys(config["phase_flags"], FLAGS)
    _keys(config["execution"], EXECUTION)
    _need(_same(config["contract"], CONTRACT) and _same(config["phase_flags"], FLAGS)
          and _same(config["execution"], EXECUTION), "runner_approval_plan")
    source_pin = _pin(config["runner_source"], SOURCE)
    files.read(SOURCE, 0o644, 128 * 1024, source_pin, keep=False)
    adapter_pin = _pin(config["adapter_approval"], ADAPTER_APPROVAL["path"], frozen=ADAPTER_APPROVAL)
    receipt_pin = _pin(config["target_receipt"], TARGET_RECEIPT["path"], frozen=TARGET_RECEIPT)
    artifact_pin = _pin(config["target_artifact"], TARGET_ARTIFACT["path"], frozen=TARGET_ARTIFACT)
    adapter = _json(files.read(adapter_pin["path"], 0o600, adapter_pin["bytes"], adapter_pin))
    _keys(adapter, "schema status revision project_root contract adapter_source inputs phase_flags")
    _need(adapter["schema"] == "EITS_NEXT_PLATE_LOCALIZATION_ADAPTER_APPROVAL_1"
          and adapter["status"] == "ADAPTER_ONLY_APPROVED" and adapter["revision"] == "M1C12T1"
          and adapter["project_root"] == str(PROJECT) and _same(adapter["contract"], TARGET_CONTRACT)
          and _same(adapter["phase_flags"], ADAPTER_FLAGS), "adapter_authority_unchanged")
    _pin(adapter["adapter_source"], ADAPTER_SOURCE["path"], frozen=ADAPTER_SOURCE)
    files.read(ADAPTER_SOURCE["path"], 0o644, ADAPTER_SOURCE["bytes"], ADAPTER_SOURCE, keep=False)
    document = _read_document_resource(files)
    for span in (GUIDE, TARGET_CONTRACT, BASE_CONTRACT, CONTRACT):
        selected = document[span["offset"]:span["offset"] + span["bytes"]]
        _need(len(selected) == span["bytes"] and _sha(selected) == span["sha256"], "contract_span_drift")
    _keys(adapter["inputs"], INPUTS)
    _need(tuple(adapter["inputs"]) == tuple(INPUTS), "adapter_input_order")
    cohort = None
    for key, (path, digest, size, mode) in INPUTS.items():
        pin = _pin(adapter["inputs"][key], path, digest=digest, size=size)
        raw = files.read(path, mode, size, pin, keep=key == "cohort")
        if key == "cohort":
            cohort = _json(raw)
    _keys(config["additional_inputs"], ADDITIONAL)
    _need(tuple(config["additional_inputs"]) == tuple(ADDITIONAL), "additional_input_order")
    for key, (path, digest, size) in ADDITIONAL.items():
        pin = _pin(config["additional_inputs"][key], path, digest=digest, size=size)
        files.read(path, 0o644, size, pin, keep=False)
    _need(type(cohort) is dict and type(cohort.get("cards")) is list and len(cohort["cards"]) == 8,
          "cohort_card_count")
    for i, card in enumerate(cohort["cards"]):
        _need(card["sample_id"] == SAMPLES[i] and card["opaque_id"] == f"plate-geometry-{i + 1:02d}", "cohort_identity")
        for key, directory, extension in (("image", "images", ".jpg"), ("upstream_label_identity", "labels", ".txt")):
            original = card[key]
            digest = original["sha256"]
            _digest(digest)
            expected_path = "data/curated/development_v1/local/plate/" + directory + "/" + digest + extension
            pin = _pin({k: original[k] for k in ("path", "sha256", "bytes", "mtime_ns")}, expected_path)
            files.read(expected_path, 0o644, pin["bytes"], pin, keep=False)  # Opaque labels, no semantic parse.
    receipt = _json(files.read(receipt_pin["path"], 0o600, receipt_pin["bytes"], receipt_pin))
    artifact = files.read(artifact_pin["path"], 0o600, artifact_pin["bytes"], artifact_pin)
    _receipt_schema(receipt, adapter)
    files.verify()
    return config, _sha(raw_config), adapter, receipt, artifact


def _receipt_schema(receipt: dict, adapter: dict) -> None:
    _keys(receipt, "schema status revision project_root pid started_ns approval source contract inputs phase_flags call_count model_calls loss_calls optimizer_steps inference_calls independent_gold quality_qualified input_pixels_persisted guards_are_point_in_time adapter_elapsed_ns runtime_versions card_ledger tensor_metadata counts target_artifact input_pins_unchanged source_and_approval_unchanged package_model_and_loss_not_imported recorded_ns utility_elapsed_ns")
    _need(receipt["schema"] == "EITS_NEXT_PLATE_LOCALIZATION_TARGET_RECEIPT_1"
          and receipt["status"] == "TARGET_RETURNED_UNREVIEWED" and receipt["revision"] == "M1C12T1"
          and receipt["project_root"] == str(PROJECT), "accepted_target_receipt_identity")
    for key, expected in (("approval", ADAPTER_APPROVAL), ("source", ADAPTER_SOURCE),
                          ("contract", TARGET_CONTRACT), ("inputs", adapter["inputs"]),
                          ("phase_flags", ADAPTER_FLAGS), ("runtime_versions", EXECUTION["runtime_versions"]),
                          ("counts", COUNTS), ("target_artifact", TARGET_ARTIFACT)):
        _need(_same(receipt[key], expected), "accepted_target_metadata")
    for key in ("independent_gold", "quality_qualified", "input_pixels_persisted"):
        _need(receipt[key] is False, "target_claim_limit")
    for key in ("guards_are_point_in_time", "input_pins_unchanged", "source_and_approval_unchanged", "package_model_and_loss_not_imported"):
        _need(receipt[key] is True, "target_guard_receipt")
    _need(_integer(receipt["call_count"]) == 1, "target_call_count")
    for key in ("model_calls", "loss_calls", "optimizer_steps", "inference_calls"):
        _need(_integer(receipt[key]) == 0, "target_phase_count")
    for key in ("started_ns", "recorded_ns", "adapter_elapsed_ns", "utility_elapsed_ns"):
        _integer(receipt[key])
    _integer(receipt["pid"], 1)
    _need(type(receipt["card_ledger"]) is list and type(receipt["tensor_metadata"]) is list
          and len(receipt["card_ledger"]) == len(receipt["tensor_metadata"]) == 8, "target_eight_rows")
    for i, (row, meta) in enumerate(zip(receipt["card_ledger"], receipt["tensor_metadata"])):
        _keys(row, "card_index opaque_id sample_id group_id role status reason geometry_record_sha256 coverage_record_sha256 geometry_freeze_sha256 complete_freeze_sha256 coverage negative_authorization review_outcome positive_anchors CH0_positive CH0_negative CH1_to_8_valid CH9_valid tensor_present transform provenance_sha256 optimizer_authorized quality_qualified")
        _need(_integer(row["card_index"]) == i and row["sample_id"] == SAMPLES[i]
              and row["opaque_id"] == f"plate-geometry-{i + 1:02d}" and row["status"] == STATUSES[i]
              and row["role"] == "internal_train" and row["optimizer_authorized"] is False
              and row["quality_qualified"] is False and row["tensor_present"] is (i in SUPERVISED), "target_row_identity")
        expected_counts = {"CH0_positive": int(i in SUPERVISED), "CH0_negative": NEGATIVES[i],
                           "CH1_to_8_valid": CORNERS[i], "CH9_valid": 0}
        for key, number in expected_counts.items():
            _need(_integer(row[key]) == number, "target_row_counts")
        names = "card_index status geometry_body_sha256 coverage_body_sha256 provenance_sha256 tensors"
        _keys(meta, names + (" tensor_counts input_range observed_corner_offset_range" if i in SUPERVISED else ""))
        _need(_integer(meta["card_index"]) == i and meta["status"] == STATUSES[i], "target_tensor_row")
        for key, corresponding in (("geometry_body_sha256", "geometry_record_sha256"),
                                   ("coverage_body_sha256", "coverage_record_sha256"),
                                   ("provenance_sha256", "provenance_sha256")):
            _digest(meta[key])
            _need(meta[key] == row[corresponding], "target_body_identity")
        if i not in SUPERVISED:
            _need(meta["tensors"] is None, "held_has_no_target_arrays")
            continue
        _keys(meta["tensors"], TENSOR_SPEC)
        for key, (shape, dtype, size) in TENSOR_SPEC.items():
            description = meta["tensors"][key]
            _keys(description, "shape dtype bytes sha256 contiguous finite")
            _need(_same(description["shape"], shape) and description["dtype"] == dtype
                  and _integer(description["bytes"]) == size and description["contiguous"] is True
                  and description["finite"] is True, "target_tensor_schema")
            _digest(description["sha256"])
        _keys(meta["tensor_counts"], "CH0_positive CH0_negative CH1_to_8_valid CH9_valid valid_pixels")
        for key, number in expected_counts.items():
            _need(_integer(meta["tensor_counts"][key]) == number, "target_tensor_counts")
        _integer(meta["tensor_counts"]["valid_pixels"], 1, 128 * 192)


def _array_metadata(array, np) -> dict:
    _need(type(array) is np.ndarray and array.dtype in (np.dtype("float32"), np.dtype("bool"))
          and array.flags.c_contiguous and not array.dtype.hasobject, "target_array_type")
    _need(bool(np.isfinite(array).all()), "target_array_finite")
    return {"shape": [int(n) for n in array.shape], "dtype": str(array.dtype), "bytes": int(array.nbytes),
            "sha256": _sha(array.tobytes(order="C")), "contiguous": True, "finite": True}


def _load_target_arrays(raw: bytes, receipt: dict, np) -> dict:
    members = [f"card{i + 1:02d}_{key}" for i in SUPERVISED for key in ("values", "valid", "valid_pixels")]
    with zipfile.ZipFile(io.BytesIO(raw)) as archive:
        infos = archive.infolist()
        _need([info.filename for info in infos] == [name + ".npy" for name in members]
              and all(info.compress_type == zipfile.ZIP_STORED and not info.flag_bits & 1
                      and info.file_size == info.compress_size and 0 < info.file_size <= 25000 for info in infos),
              "exact_fifteen_npz_members")
    result = {}
    with np.load(io.BytesIO(raw), allow_pickle=False) as archive:
        _need(archive.files == members, "npz_array_names")
        for i in SUPERVISED:
            for key in ("values", "valid", "valid_pixels"):
                name = f"card{i + 1:02d}_{key}"
                array = archive[name]
                _need(_same(_array_metadata(array, np), receipt["tensor_metadata"][i]["tensors"][key]),
                      "npz_array_identity")
                result[name] = array
    _need(len(result) == 15, "npz_array_count")
    return result


def _execute_source(files: _Files, module, path: str) -> None:
    _need(path in files.records, "source_was_admitted")
    mode, identity, digest = files.records[path]
    raw = files.read(path, mode, identity[5],
                     {"path": path, "bytes": identity[5], "mtime_ns": identity[6], "sha256": digest})
    # Execute the guarded source bytes, never an existing unpinned project .pyc.
    exec(compile(raw, str(PROJECT / path), "exec", dont_inherit=True), module.__dict__)
    _need(Path(module.__file__).absolute() == PROJECT / path, "loaded_source_identity")


def _direct_module(files: _Files, name: str, path: str, *, package=False, defer=False):
    _need(name not in sys.modules, "fresh_module_lifetime")
    location = PROJECT / path
    spec = importlib.util.spec_from_file_location(name, location,
                submodule_search_locations=[str(location.parent)] if package else None)
    _need(spec is not None and spec.loader is not None, "source_loader")
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    if not defer:
        _execute_source(files, module, path)
    if "." in name:
        parent_name, child_name = name.rsplit(".", 1)
        _need(parent_name in sys.modules, "loaded_private_package_parent")
        setattr(sys.modules[parent_name], child_name, module)
    return module


def _card_metadata(card, row: dict, accepted: dict, np, torch) -> dict:
    _need(type(card.card_index) is int and card.card_index == row["card_index"]
          and card.opaque_id == row["opaque_id"] and card.sample_id == row["sample_id"]
          and card.group_id == row["group_id"] and card.status == row["status"]
          and card.reason == row["reason"] and _same(card.transform, row["transform"]), "reconstituted_card_identity")
    meta = {"card_index": card.card_index, "status": card.status,
            "geometry_body_sha256": _sha(card.geometry_body_canonical),
            "coverage_body_sha256": _sha(card.coverage_body_canonical),
            "provenance_sha256": _sha(card.provenance_canonical), "tensors": None}
    tensors = {key: getattr(card, key) for key in TENSOR_SPEC}
    if card.card_index not in SUPERVISED:
        _need(all(value is None for value in tensors.values()), "held_reconstitution_tensors")
    else:
        arrays = {}
        for key, tensor in tensors.items():
            expected_dtype = torch.float32 if TENSOR_SPEC[key][1] == "float32" else torch.bool
            _need(type(tensor) is torch.Tensor and tensor.device.type == "cpu" and tensor.dtype == expected_dtype
                  and tensor.is_contiguous() and not tensor.requires_grad, "reconstituted_tensor_type")
            arrays[key] = tensor.numpy()
        meta["tensors"] = {key: _array_metadata(array, np) for key, array in arrays.items()}
        values, valid = arrays["values"], arrays["valid"]
        _need(not bool(values[~valid].any()) and not bool(valid[:, 9].any()), "immutable_partial_masks")
        meta["tensor_counts"] = {"CH0_positive": int((valid[:, 0] & (values[:, 0] == 1)).sum()),
                                 "CH0_negative": int((valid[:, 0] & (values[:, 0] == 0)).sum()),
                                 "CH1_to_8_valid": int(valid[:, 1:9].sum()), "CH9_valid": int(valid[:, 9].sum()),
                                 "valid_pixels": int(arrays["valid_pixels"].sum())}
        meta["input_range"] = [float(arrays["input"].min()), float(arrays["input"].max())]
        corners = values[:, 1:9][valid[:, 1:9]]
        meta["observed_corner_offset_range"] = [float(corners.min()), float(corners.max())] if corners.size else None
    _need(_same(meta, accepted), "reconstituted_tensor_metadata")
    return meta


def _reconstitute(files: _Files, receipt: dict, artifact: bytes, np, torch):
    arrays = _load_target_arrays(artifact, receipt, np)
    files.verify()
    adapter = _direct_module(files, "_eits_m1c12o_adapter", ADAPTER_SOURCE["path"])
    cards, ledger = adapter.load_approved_plate_cards()  # Exactly one new, separately approved reconstitution.
    _need(type(cards) is tuple and type(ledger) is tuple and len(cards) == len(ledger) == 8
          and _same(list(ledger), receipt["card_ledger"]), "full_reconstituted_eight_ledger")
    for i, card in enumerate(cards):
        _card_metadata(card, ledger[i], receipt["tensor_metadata"][i], np, torch)
        if i in SUPERVISED:
            for key in ("values", "valid", "valid_pixels"):
                actual, expected = getattr(card, key).numpy(), arrays[f"card{i + 1:02d}_{key}"]
                _need(np.array_equal(actual, expected) and actual.tobytes(order="C") == expected.tobytes(order="C"),
                      "reconstitution_npz_numeric_equality")
    files.verify()
    return cards, list(ledger)


def _parameter_digest(model, np, torch) -> dict:
    digest, count, elements, byte_count, finite = hashlib.sha256(), 0, 0, 0, True
    for name, parameter in model.named_parameters():
        _need(parameter.device.type == "cpu" and parameter.dtype == torch.float32
              and parameter.requires_grad, "cpu_fp32_model_parameters")
        array = parameter.detach().contiguous().numpy().astype(np.dtype("<f4"), copy=False)
        raw = array.tobytes(order="C")
        header = _canonical({"name": name, "shape": [int(n) for n in parameter.shape],
                             "dtype": "float32", "bytes": len(raw)})
        digest.update(len(header).to_bytes(8, "big"))
        digest.update(header)
        digest.update(len(raw).to_bytes(8, "big"))
        digest.update(raw)
        count += 1
        elements += int(parameter.numel())
        byte_count += len(raw)
        finite = finite and bool(np.isfinite(array).all())
    _need(elements == 26362 and byte_count == 105448 and count == 24, "frozen_parameter_count")
    return {"schema": DIGEST_SCHEMA, "sha256": digest.hexdigest(), "named_parameters": count,
            "parameter_elements": elements, "FP32_bytes": byte_count, "finite": finite,
            "algorithm": "insertion_order_u64BE_header_length_canonical_header_u64BE_raw_length_little_endian_FP32_C_raw"}


def _gradients(parameters, torch) -> None:
    for parameter in parameters:
        gradient = parameter.grad
        _need(gradient is not None and gradient.device.type == "cpu" and gradient.dtype == torch.float32
              and gradient.shape == parameter.shape and bool(torch.isfinite(gradient).all()), "present_finite_gradient")


def _optimizer_finite(optimizer, parameters, returned_steps: int, torch) -> None:
    _need(set(optimizer.state) == set(parameters), "optimizer_parameter_states")
    for parameter in parameters:
        _need(bool(torch.isfinite(parameter).all()), "post_step_parameter_finite")
        state = optimizer.state[parameter]
        _keys(state, "step exp_avg exp_avg_sq")
        for key, value in state.items():
            _need(type(value) is torch.Tensor and value.device.type == "cpu" and value.dtype == torch.float32
                  and bool(torch.isfinite(value).all()), "post_step_optimizer_state_finite")
            if key == "step":
                _need(value.numel() == 1 and float(value.item()) == returned_steps, "optimizer_step_state")
            else:
                _need(value.shape == parameter.shape, "optimizer_moment_shape")


class _Evidence:
    def __init__(self) -> None:
        self.stack, self.fd, self.directory = ExitStack(), None, None
        self.rows, self.lines, self.pending = [], [], None
        self.closed, self.namespace_created = False, False

    def open(self) -> None:
        parent, name = _parent(self.stack, OUTPUT)
        self.parent, self.name = parent, name
        try:
            os.stat(name, dir_fd=parent, follow_symlinks=False)
        except FileNotFoundError:
            pass
        else:
            raise PlatePilotHold("runtime_namespace_preexists")
        os.mkdir(name, 0o700, dir_fd=parent)
        self.namespace_created = True
        self.directory = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent)
        self.stack.callback(os.close, self.directory)
        info = os.fstat(self.directory)
        _need(stat.S_ISDIR(info.st_mode) and stat.S_IMODE(info.st_mode) == 0o700
              and info.st_uid == os.getuid(), "runtime_directory_identity")
        self.directory_identity = (info.st_dev, info.st_ino, info.st_mode, info.st_uid)
        os.fsync(parent)
        self.fd = os.open("journal.jsonl", os.O_RDWR | os.O_APPEND | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                          0o600, dir_fd=self.directory)
        self.stack.callback(os.close, self.fd)
        self.journal_identity = _regular(os.fstat(self.fd), 0o600)[:5]
        os.fsync(self.fd)
        os.fsync(self.directory)

    def guard(self, *, require_journal=True) -> None:
        _need(self.directory is not None, "runtime_directory_unavailable")
        info = os.stat(self.name, dir_fd=self.parent, follow_symlinks=False)
        _need(stat.S_ISDIR(info.st_mode) and (info.st_dev, info.st_ino, info.st_mode, info.st_uid)
              == self.directory_identity, "runtime_namespace_drift")
        if require_journal:
            _need(self.fd is not None, "journal_unavailable")
            _need(_regular(os.fstat(self.fd), 0o600)[:5] == self.journal_identity
                  == _regular(os.stat("journal.jsonl", dir_fd=self.directory, follow_symlinks=False), 0o600)[:5],
                  "journal_identity_drift")

    def append(self, body: dict) -> None:
        self.guard()
        _need(self.pending is None and len(self.rows) < 42, "journal_append_state")
        _need(os.fstat(self.fd).st_size == sum(len(line) for line in self.lines), "journal_unexpected_tail")
        record = dict(body)
        record.update({"schema": "EITS_NEXT_PLATE_PILOT_JOURNAL_1", "sequence": len(self.rows) + 1,
                       "previous_record_sha256": self.rows[-1]["record_sha256"] if self.rows else GENESIS})
        record["record_sha256"] = _sha(_canonical(record))  # The SHA field is absent while this body is hashed.
        line = _canonical(record) + b"\n"
        _need(os.fstat(self.fd).st_size + len(line) <= JOURNAL_LIMIT, "journal_byte_cap")
        self.pending = {"record": record, "line_sha256": _sha(line), "line_bytes": len(line),
                        "bytes_written": 0, "file_fsync_returned": False}
        offset = 0
        while offset < len(line):
            written = os.write(self.fd, line[offset:])
            _need(written > 0, "short_journal_write")
            offset += written
            self.pending["bytes_written"] = offset
        os.fsync(self.fd)
        self.pending["file_fsync_returned"] = True
        self.rows.append(record)
        self.lines.append(line)
        self.pending = None

    def journal_receipt(self) -> dict:
        self.guard()
        before = _regular(os.fstat(self.fd), 0o600)
        _need(before[5] <= JOURNAL_LIMIT, "journal_snapshot_bound")
        raw = os.pread(self.fd, before[5] + 1, 0)
        _need(len(raw) == before[5] and before == _regular(os.fstat(self.fd), 0o600), "journal_snapshot_drift")
        expected = b"".join(self.lines)
        if self.pending is not None:
            line = _canonical(self.pending["record"]) + b"\n"
            expected += line[:self.pending["bytes_written"]]
        _need(raw == expected, "journal_actual_bytes_match_known_writes")
        return {"path": OUTPUT + "/journal.jsonl", "sha256": _sha(raw), "bytes": len(raw),
                "mtime_ns": before[6], "durably_recorded_rows": len(self.rows),
                "actual_LF_count": raw.count(b"\n"),
                "last_durably_recorded_sha256": self.rows[-1]["record_sha256"] if self.rows else GENESIS,
                "pending_record": self.pending, "chain_algorithm": CHAIN_ALGORITHM}

    def publish_terminal(self, payload: dict) -> dict:
        self.guard(require_journal=False)
        raw = _canonical(payload) + b"\n"
        _need(len(raw) <= 256 * 1024, "terminal_byte_bound")
        fd = os.open("terminal.json", os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW,
                     0o600, dir_fd=self.directory)
        try:
            before = _regular(os.fstat(fd), 0o600)[:5]
            offset = 0
            while offset < len(raw):
                written = os.write(fd, raw[offset:])
                _need(written > 0, "short_terminal_write")
                offset += written
            os.fsync(fd)
            os.fsync(self.directory)
            info = _regular(os.fstat(fd), 0o600)
            _need(info[:5] == before == _regular(os.stat("terminal.json", dir_fd=self.directory, follow_symlinks=False), 0o600)[:5]
                  and os.pread(fd, len(raw) + 1, 0) == raw, "terminal_full_readback")
            return {"path": OUTPUT + "/terminal.json", "sha256": _sha(raw), "bytes": len(raw), "mtime_ns": info[6]}
        finally:
            os.close(fd)

    def close(self) -> None:
        if not self.closed:
            self.closed = True
            self.stack.close()


def _console(status: str, terminal_pin, counters: dict) -> None:
    # A stdout failure cannot change or remove the already frozen terminal payload.
    raw = _canonical({"status": status, "terminal": terminal_pin,
                      "optimizer_calls_returned": counters["optimizer_calls_returned"],
                      "process_exit_established": False}) + b"\n"
    _need(len(raw) <= 2048, "console_summary_bound")
    offset = 0
    while offset < len(raw):
        written = os.write(1, raw[offset:])
        _need(written > 0, "short_console_write")
        offset += written


def run_fixed_plate_pilot() -> dict:
    """Execute only the later root-reviewed fixed optimizer approval.

    Returns a fully published terminal payload on success; raises a bounded
    PlatePilotHold after a failure. There is no import-time invocation or CLI.
    This API never treats its return or terminal publication as process exit.
    """
    files, evidence = _Files(), None
    started_ns, started_clock = time.time_ns(), time.monotonic_ns()
    counters = {key: 0 for key in ("visits_started", "visits_completed", "eligible_visits", "held_visits",
                "forward_calls_entered", "forward_calls_returned", "loss_calls_entered", "loss_calls_returned",
                "backward_calls_entered", "backward_calls_returned", "step_intents_durable",
                "optimizer_calls_entered", "optimizer_calls_returned", "steps_finite_verified",
                "CH0_positive_uses", "CH0_negative_uses", "CH1_to_8_uses", "CH9_uses")}
    config = receipt = cards = ledger = model = optimizer = np = torch = None
    approval_sha = initial_digest = final_digest = None
    visit_ledger, handlers, phase, failure = [], {}, "PREFLIGHT", None
    old_bytecode = sys.dont_write_bytecode
    terminal_payload = terminal_pin = None
    cleanup_failures = []
    try:
        config, approval_sha, adapter_approval, receipt, artifact = _preflight(files)
        _need(threading.current_thread() is threading.main_thread(), "serialized_main_thread_required")
        evidence = _Evidence()
        phase = "RUNTIME_NAMESPACE_OPEN"
        evidence.open()
        def cancelled(signum, _frame):
            raise _Cancellation(signum)
        for signum in (signal.SIGINT, signal.SIGTERM):
            handlers[signum] = signal.getsignal(signum)
            signal.signal(signum, cancelled)
        sys.dont_write_bytecode = True  # Lazy imports must not create cache artifacts outside the namespace.
        phase = "LAZY_DEPENDENCIES"
        import numpy as np
        import PIL
        import torch
        versions = {"python": platform.python_version(), "numpy": np.__version__, "Pillow": PIL.__version__, "torch": torch.__version__}
        _need(_same(versions, EXECUTION["runtime_versions"]) and sys.byteorder == "little"
              and torch.get_default_dtype() == torch.float32, "frozen_runtime_versions_FP32")
        site = PROJECT / ".venv/lib/python3.12/site-packages"
        for module, path in ((np, site / "numpy/__init__.py"), (PIL, site / "PIL/__init__.py"),
                             (torch, site / "torch/__init__.py")):
            _need(Path(module.__file__).absolute() == path, "loaded_runtime_package_path")
        for name, key in (("torch.optim.adamw", "adamw_source"), ("torch.optim.adam", "adam_source"),
                          ("torch.nn.utils.clip_grad", "clip_grad_source")):
            module = sys.modules.get(name)
            _need(module is not None and Path(module.__file__).absolute() == PROJECT / ADDITIONAL[key][0],
                  "loaded_optimizer_primary_source_path")
        _need(torch.optim.AdamW is sys.modules["torch.optim.adamw"].AdamW
              and torch.nn.utils.clip_grad_norm_ is sys.modules["torch.nn.utils.clip_grad"].clip_grad_norm_,
              "actual_optimizer_clip_bindings")
        torch.set_num_threads(2)
        torch.set_num_interop_threads(1)
        torch.use_deterministic_algorithms(True)
        phase = "TARGET_RECONSTITUTION"
        cards, ledger = _reconstitute(files, receipt, artifact, np, torch)
        del artifact
        files.verify()  # Full admission ends before package/model initialization.
        phase = "FRESH_MODEL_INIT"
        package = _direct_module(files, "_eits_m1c12o_ml", ADDITIONAL["ml_package"][0], package=True, defer=True)
        _direct_module(files, "_eits_m1c12o_ml.graphs", INPUTS["graph_source"][0])
        _direct_module(files, "_eits_m1c12o_ml.model", INPUTS["model_source"][0])
        _execute_source(files, package, ADDITIONAL["ml_package"][0])
        losses_module = _direct_module(files, "_eits_m1c12o_ml.losses", INPUTS["loss_source"][0])
        _need(Path(sys.modules["_eits_m1c12o_ml.model"].__file__).absolute() == PROJECT / INPUTS["model_source"][0]
              and Path(sys.modules["_eits_m1c12o_ml.graphs"].__file__).absolute() == PROJECT / INPUTS["graph_source"][0], "loaded_model_graph_paths")
        files.verify()
        random.seed(1729)
        np.random.seed(1729)
        torch.manual_seed(1729)
        with torch.device("cpu"):
            model = package.build_model("plate_roi128x192")
        model.train()
        parameters = tuple(model.parameters())
        initial_digest = _parameter_digest(model, np, torch)
        _need(initial_digest["finite"], "initial_parameter_finite")
        criterion = losses_module.PartialTaskLoss("plate_roi128x192", bce_weight=1.0,
                    regression_weight=1.0, class_weight=1.0, ctc_weight=1.0)
        optimizer = torch.optim.AdamW(model.parameters(), lr=0.0003, weight_decay=0.0001,
                    betas=(0.9, 0.999), eps=1e-8, amsgrad=False, maximize=False, foreach=False,
                    capturable=False, differentiable=False, fused=False)
        for pass_index in range(2):
            for card_index in range(8):
                phase = "VISIT_ADMISSION"
                files.verify()
                evidence.guard()
                card, row = cards[card_index], ledger[card_index]
                _card_metadata(card, row, receipt["tensor_metadata"][card_index], np, torch)
                counters["visits_started"] += 1
                identity = {key: row[key] for key in ("card_index", "opaque_id", "sample_id", "group_id", "status", "reason")}
                visit = {"pass_index": pass_index, **identity, "completed": False, "outcome": "STARTED",
                         "metrics": None, "step_intent_sequence": None, "optimizer_call_entered": False,
                         "optimizer_call_returned": False, "post_step_finite_verified": False}
                visit_ledger.append(visit)
                body = {"pass_index": pass_index, "card_index": card_index, "identity": identity,
                        "kind": "VISIT_BEGIN", "status": card.status, "counters": dict(counters),
                        "metrics": None, "elapsed_ns": time.monotonic_ns() - started_clock}
                evidence.append(body)
                if card_index not in SUPERVISED:
                    counters["held_visits"] += 1
                    visit["outcome"] = "HELD_NO_MODEL_LOSS_BACKWARD_OR_STEP"
                else:
                    counters["eligible_visits"] += 1
                    phase = "ELIGIBLE_FORWARD"
                    optimizer.zero_grad(set_to_none=True)  # Every eligible visit starts without accumulated gradients.
                    supervision = losses_module.Supervision(dense={"corners": losses_module.DenseTarget(card.values, card.valid)})
                    with torch.enable_grad():
                        counters["forward_calls_entered"] += 1
                        result = model(card.input)
                        counters["forward_calls_returned"] += 1
                        _keys(result.outputs, "corners")
                        prediction = result.outputs["corners"]
                        _need(prediction.device.type == "cpu" and prediction.dtype == torch.float32
                              and tuple(prediction.shape) == (1, 10, 16, 24) and bool(torch.isfinite(prediction).all())
                              and result.state is None, "finite_full_raw_plate_head")
                        phase = "LOSS"
                        counters["loss_calls_entered"] += 1
                        losses = criterion(result.outputs, supervision)
                        counters["loss_calls_returned"] += 1
                        _keys(losses.components, "corners/bce corners/regression")
                        _keys(losses.supervised_elements, "corners/bce corners/regression")
                        expected_elements = {"corners/bce": 1 + NEGATIVES[card_index], "corners/regression": CORNERS[card_index]}
                        _need(_same(losses.supervised_elements, expected_elements)
                              and bool(torch.isfinite(losses.total))
                              and all(bool(torch.isfinite(v)) for v in losses.components.values()), "finite_loss_and_exact_counts")
                        counters["CH0_positive_uses"] += 1
                        counters["CH0_negative_uses"] += NEGATIVES[card_index]
                        counters["CH1_to_8_uses"] += CORNERS[card_index]
                        phase = "BACKWARD"
                        counters["backward_calls_entered"] += 1
                        losses.total.backward()
                        counters["backward_calls_returned"] += 1
                    _gradients(parameters, torch)
                    phase = "CLIP"
                    preclip_norm = torch.nn.utils.clip_grad_norm_(parameters, max_norm=1.0, norm_type=2.0,
                                       error_if_nonfinite=True, foreach=False)
                    norm = float(preclip_norm.item())
                    _need(math.isfinite(norm) and norm > 0.0, "positive_finite_preclip_norm")
                    _gradients(parameters, torch)
                    metrics = {"total_loss": float(losses.total.detach().item()),
                               "components": {key: float(value.detach().item()) for key, value in losses.components.items()},
                               "supervised_elements": dict(losses.supervised_elements), "gradient_norm_PRECLIP": norm,
                               "element_uses": {"CH0_positive": 1, "CH0_negative": NEGATIVES[card_index],
                                                "CH1_to_8": CORNERS[card_index], "CH9": 0}}
                    visit["metrics"] = metrics
                    phase = "STEP_INTENT"
                    evidence.append({**body, "kind": "STEP_INTENT", "counters": dict(counters),
                                     "metrics": metrics, "elapsed_ns": time.monotonic_ns() - started_clock})
                    counters["step_intents_durable"] += 1
                    visit["step_intent_sequence"] = len(evidence.rows)
                    phase = "OPTIMIZER_CALL"
                    counters["optimizer_calls_entered"] += 1
                    visit["optimizer_call_entered"] = True
                    optimizer.step()  # No closure, hidden forward, scheduler or custom update.
                    counters["optimizer_calls_returned"] += 1
                    visit["optimizer_call_returned"] = True
                    phase = "POST_STEP_FINITE"
                    _optimizer_finite(optimizer, parameters, counters["optimizer_calls_returned"], torch)
                    counters["steps_finite_verified"] += 1
                    visit["post_step_finite_verified"] = True
                    visit["outcome"] = "RETURNED_STEP_FINITE_VERIFIED"
                    del result, prediction, losses, supervision
                counters["visits_completed"] += 1
                visit["completed"] = True
                phase = "VISIT_END"
                evidence.append({**body, "kind": "VISIT_END", "counters": dict(counters),
                                 "metrics": visit["metrics"], "elapsed_ns": time.monotonic_ns() - started_clock})
        phase = "FINAL_ACCOUNTING"
        expected = {"visits_started": 16, "visits_completed": 16, "eligible_visits": 10, "held_visits": 6,
                    "forward_calls_entered": 10, "forward_calls_returned": 10, "loss_calls_entered": 10,
                    "loss_calls_returned": 10, "backward_calls_entered": 10, "backward_calls_returned": 10,
                    "step_intents_durable": 10, "optimizer_calls_entered": 10, "optimizer_calls_returned": 10,
                    "steps_finite_verified": 10, "CH0_positive_uses": 10, "CH0_negative_uses": 1632,
                    "CH1_to_8_uses": 48, "CH9_uses": 0}
        _need(_same(counters, expected) and len(evidence.rows) == 42 and len(visit_ledger) == 16, "fixed_success_accounting")
        final_digest = _parameter_digest(model, np, torch)
        _need(final_digest["finite"], "final_parameter_finite")
        phase = "PRE_TERMINAL_GUARDS"
        files.verify()
    except BaseException as error:
        exception_class = type(error).__name__
        if type(exception_class) is not str or re.fullmatch(r"[A-Za-z_][A-Za-z0-9_]{0,79}", exception_class) is None:
            exception_class = "UNAVAILABLE"
        failure = {"exception_class": exception_class, "phase": phase, "code": error.code if isinstance(error, PlatePilotHold) else
                   "signal_cancellation" if isinstance(error, _Cancellation) else
                   "keyboard_cancellation" if isinstance(error, KeyboardInterrupt) else "dependency_or_execution_failure",
                   "signal": error.signum if isinstance(error, _Cancellation) else None,
                   "partial_optimizer_mutation_possible": counters["optimizer_calls_entered"] > counters["optimizer_calls_returned"]}
        if model is not None and np is not None and torch is not None:
            try:
                final_digest = _parameter_digest(model, np, torch)
            except BaseException:
                final_digest = None
        if evidence is not None:
            try:
                files.verify()
            except BaseException:
                failure["pre_terminal_guard_failure"] = True
    finally:
        # Stop cancellation handlers before durable failure accounting; restore the caller's exact handlers.
        for signum, handler in handlers.items():
            try:
                signal.signal(signum, handler)
            except BaseException:
                cleanup_failures.append("signal_handler_restore")
        sys.dont_write_bytecode = old_bytecode
    status = "PIPELINE_COMPLETED_DEVELOPMENT_ONLY" if failure is None else "FAILED_OR_PARTIAL_UPDATE"
    if cleanup_failures and failure is None:
        status = "FAILED_OR_PARTIAL_UPDATE"
        failure = {"exception_class": None, "phase": "CONTROL_CLEANUP", "code": "signal_handler_restore", "partial_optimizer_mutation_possible": False}
    if evidence is None or not evidence.namespace_created:
        if evidence is not None:
            try:
                evidence.close()
            except BaseException:
                cleanup_failures.append("pre_namespace_close")
        try:
            _console("HOLD_BEFORE_RUNTIME_NAMESPACE", None, counters)
        except BaseException:
            pass
        raise PlatePilotHold(failure["code"] if failure else "runtime_namespace_creation") from None
    try:
        journal_receipt = evidence.journal_receipt()
    except BaseException:
        journal_receipt = {"path": OUTPUT + "/journal.jsonl", "snapshot_failure": True,
                           "durably_recorded_rows": len(evidence.rows), "pending_record": evidence.pending,
                           "chain_algorithm": CHAIN_ALGORITHM}
        status = "FAILED_OR_PARTIAL_UPDATE"
        if failure is None:
            failure = {"exception_class": None, "phase": "JOURNAL_SNAPSHOT", "code": "journal_snapshot_failure", "partial_optimizer_mutation_possible": False}
    terminal_payload = {
        "schema": "EITS_NEXT_PLATE_LOCALIZATION_PILOT_TERMINAL_1", "revision": "M1C12O2", "status": status,
        "project_root": str(PROJECT), "pid": os.getpid(), "started_ns": started_ns, "recorded_ns": time.time_ns(),
        "monotonic_elapsed_ns": time.monotonic_ns() - started_clock, "process_exit_established": False,
        "approval": {"path": APPROVAL, "sha256": approval_sha}, "contract": CONTRACT,
        "runner_source": config["runner_source"] if config is not None else None,
        "adapter_approval": ADAPTER_APPROVAL, "accepted_target_receipt": TARGET_RECEIPT,
        "accepted_target_artifact": TARGET_ARTIFACT, "execution": EXECUTION, "phase_flags": FLAGS,
        "adapter_authority_unchanged": ADAPTER_FLAGS, "adapter_reconstitution_returned": cards is not None,
        "all_eight_card_ledger": ledger if ledger is not None else receipt["card_ledger"] if receipt is not None else None,
        "visit_ledger": visit_ledger, "actual_counters": counters, "journal": journal_receipt,
        "counter_semantics": {"entered": "process_local_invocation_site_reached_before_call_not_delivery_proof",
                              "returned": "incremented_after_function_return_observed",
                              "exception_boundary": "signal_or_exception_can_leave_unreturned_call_effects_unknown",
                              "STEP_INTENT": "durable_intent_only_not_actual_call_or_mutation_proof"},
        "initial_parameters": initial_digest, "final_parameters": final_digest,
        "parameter_digest_changed": initial_digest["sha256"] != final_digest["sha256"] if initial_digest and final_digest else None,
        "parameter_digest_schema": DIGEST_SCHEMA, "input_guards": files.pins(), "full_guard_rechecks_returned": files.verify_calls,
        "guards_are_point_in_time": True, "failure": failure, "control_cleanup_failures": cleanup_failures,
        "limits": {"negative_per_positive": 163.2, "unique_supervised_cards": 5, "observed_quads": 3,
                   "CH9_direct_supervision": False, "CH9_can_change_via_shared_features_or_decay": True,
                   "learning_or_generalization_claim": False, "independent_gold": False, "quality_qualified": False,
                   "validation_test_calls": 0, "extra_evaluation_forwards": 0, "inference_calls": 0,
                   "checkpoint_or_weight_export": False, "native_or_board_qualification": False},
    }
    infrastructure_failure = None
    try:
        terminal_pin = evidence.publish_terminal(terminal_payload)
    except BaseException:
        infrastructure_failure = "terminal_publication_failure"
    try:
        evidence.close()
    except BaseException:
        infrastructure_failure = infrastructure_failure or "artifact_close_failure"
    try:
        _console("INFRASTRUCTURE_FAILURE" if infrastructure_failure else status, terminal_pin, counters)
    except BaseException:
        infrastructure_failure = infrastructure_failure or "console_publication_failure"
    if infrastructure_failure:
        raise PlatePilotHold(infrastructure_failure) from None
    if failure is not None:
        raise PlatePilotHold(failure["code"]) from None
    return terminal_payload
