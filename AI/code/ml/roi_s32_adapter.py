"""Package 2 synthetic-only raw-head envelope and atomic frame publication.

This is a NEW adapter contract, not a firmware wire ABI or calibration of the
Package 1 model. Real packages with VALUE_UNSET head units remain NUMERIC_OPEN.
The separate pinned fixture grants common units only for explicitly declared
synthetic tests. Pixel preprocessing remains DECLARED_NOT_EXECUTED (Package 3).
No model execution, scheduling, training, physical IO or demo is performed here.
"""
from __future__ import annotations

from dataclasses import dataclass
from functools import wraps
import hashlib
import json
from pathlib import Path
import struct
from threading import Lock
from types import MappingProxyType

import numpy as np

from .dev_graphs import canonical_sha256, load_dev_graph_tables, owned_json
from .numeric_package import load_numeric_packages, numeric_package_snapshot, package_sha256
from .roi_ctc_s32 import decode_ctc_s32, decode_helmet_s32


ROOT = Path(__file__).resolve().parents[2]
DEFAULT_SYNTHETIC_PROFILE_PATH = ROOT / "configs/dev/roi_s32_synthetic_profile_v1.json"
PROFILE_FILE_SHA256 = "cfbe4d7cd164f2107b58703ee6fb74ad299314a4eed75f0b94fcd557d5839083"
PROFILE_SHA256 = "c28e4689956d69939de6374cd38fe19d4b69d751035e960054e76ba038288ea6"
SCOPE = "PACKAGE2_SYNTHETIC_TEST_ONLY"
ADAPTER_SCHEMA = "EITS_ROI_S32_ADAPTER_1"
HEAD_SCHEMA_VERSION = 1
HEADER_BYTES = 512
WIRE_MAGIC = b"EITSRW02"
REQUEST_SCHEMA = "EITS_ROI_S32_HEAD_REQUEST_1"
PREPROCESSING = "DECLARED_NOT_EXECUTED_TRANSFER_TO_PACKAGE3"

REQUEST_DIFFERENCES = {
    "predecessor": "Package1 head metadata; no historical request envelope exists",
    "new_contract": True,
    "changes": ["Caller explicitly binds canonical decimal job/frame/epoch and lease identities",
                "Adapter head schema v1 binds original package schema/version and complete head metadata",
                "Expected payload digest is a separate trusted caller declaration"],
    "unchanged": ["Package1 real_scale VALUE_UNSET and decoder_admission remain unchanged"],
}
ENVELOPE_DIFFERENCES = {
    "predecessor": "Firmware EitsRoiRawRef plus trusted callback interface; no serialized predecessor",
    "new_contract": True,
    "changes": ["Raw S32LE plus versioned JSON identity envelope and 512-byte binary adapter header",
                "Separate synthetic common-unit admission; never qualification of the base model",
                "Wrapper owns whole-frame atomicity, gap invalidation and cross-epoch replay rejection",
                "Decoded text is output only; C reader supplies raw typed int32 words"],
    "unchanged": ["Firmware/oracles and Package1 graph/numeric packages are read-only",
                  "Pixel preprocessing remains DECLARED_NOT_EXECUTED"],
}


class NumericOpenError(ValueError):
    pass


def _canonical(value):
    return json.dumps(owned_json(value), sort_keys=True, separators=(",", ":"),
                      ensure_ascii=True, allow_nan=False).encode("ascii")


def _scope(value):
    if type(value) is not str or value != SCOPE:
        raise ValueError("SYNTHETIC_SCOPE_REQUIRED")


def _profile(profile):
    profile = owned_json(profile)
    if type(profile) is not dict or canonical_sha256(profile) != PROFILE_SHA256:
        raise ValueError("SYNTHETIC_PROFILE_IDENTITY")
    for path, digest in profile["oracle_sources"].items():
        if hashlib.sha256((ROOT / path).read_bytes()).hexdigest() != digest:
            raise ValueError("CTC_ORACLE_SOURCE_CHANGED")
    if hashlib.sha256((ROOT / "software/ml/model.py").read_bytes()).hexdigest() != profile["source_model_sha256"]:
        raise ValueError("PACKAGE1_MODEL_SOURCE_CHANGED")
    return profile


def load_synthetic_profile(path=DEFAULT_SYNTHETIC_PROFILE_PATH):
    raw = Path(path).read_bytes()
    if hashlib.sha256(raw).hexdigest() != PROFILE_FILE_SHA256:
        raise ValueError("SYNTHETIC_PROFILE_FILE_IDENTITY")
    return _profile(json.loads(raw))


def _package(package):
    if type(package) is not dict or type(package.get("graph_id")) is not str:
        raise ValueError("PACKAGE_IDENTITY")
    graphs = load_dev_graph_tables()
    if package["graph_id"] not in graphs:
        raise ValueError("PACKAGE_IDENTITY")
    return numeric_package_snapshot(package, graphs[package["graph_id"]])


def _head(package, head_id):
    if type(head_id) is not str:
        raise ValueError("HEAD_IDENTITY")
    heads = [head for head in package["heads"] if head["id"] == head_id]
    if len(heads) != 1 or head_id not in ("logits", "ctc_head"):
        raise ValueError("UNSUPPORTED_ROI_HEAD")
    head = heads[0]
    shape = [3, 1, 1] if head_id == "logits" else [36, 1, 40]
    if (head["shape_chw"] != shape or head["layout"] != "CHW" or
            head["dtype"] != "S32" or head["endianness"] != "little" or head["zero_point"] != 0):
        raise ValueError("HEAD_METADATA")
    return head


def require_real_package_decoder_admission(package, head_id):
    """A real Package1 record is NOT the synthetic fixture admission object."""
    package = _package(package)
    head = _head(package, head_id)
    if head["real_scale"]["value"] == "VALUE_UNSET":
        raise NumericOpenError("NUMERIC_OPEN: Package1 per-class units are VALUE_UNSET")
    # There is no approved real-model admission format in this package release.
    raise NumericOpenError("NUMERIC_OPEN: no trusted real-model common-unit qualification")


def _decimal(value, bits, *, nonzero=False):
    if (type(value) is not str or not value or not value.isascii() or
            not value.isdecimal() or (len(value) > 1 and value[0] == "0") or len(value) > 20):
        raise ValueError("IDENTITY_CANONICAL_DECIMAL_REQUIRED")
    number = int(value)
    if number >= 1 << bits or (nonzero and number == 0):
        raise ValueError("IDENTITY_RANGE")
    return number


def _identity(identity):
    widths = {"job_id": 32, "frame_id": 64, "epoch": 32,
              "candidate_id": 64, "lease_id": 64, "generation": 32}
    if type(identity) is not dict or set(identity) != set(widths):
        raise ValueError("IDENTITY_FIELDS")
    for key, bits in widths.items():
        _decimal(identity[key], bits, nonzero=key != "frame_id")
    return dict(identity)


def _digest(value):
    if (type(value) is not str or len(value) != 64 or value == "0" * 64 or
            any(c not in "0123456789abcdef" for c in value)):
        raise ValueError("SHA256_REQUIRED")
    return value


def _head_schema(package, head):
    return {"adapter_head_schema_version": HEAD_SCHEMA_VERSION,
            "package_schema": package["schema"], "package_version": package["version"],
            "head": owned_json(head),
            "blank_index": head["channel_order"].index("CTC_BLANK") if head["id"] == "ctc_head" else None}


def make_head_request(package, head_id, *, identity, parameters_sha256, expected_payload_sha256):
    """Bind caller identities and an expected digest; do not grant admission."""
    package = _package(package)
    head = _head(package, head_id)
    schema = _head_schema(package, head)
    return {"schema": REQUEST_SCHEMA, "differences_from_predecessor": owned_json(REQUEST_DIFFERENCES),
            "package_binding": {"graph_id": package["graph_id"], "id": package["id"],
                "schema": package["schema"], "version": package["version"],
                "graph_sha256": package["graph_sha256"], "numeric_sha256": package_sha256(package)},
            "head_schema": schema, "head_metadata_sha256": canonical_sha256(schema),
            "identity": _identity(identity), "parameters_sha256": _digest(parameters_sha256),
            "expected_payload_sha256": _digest(expected_payload_sha256),
            "payload_bytes": 12 if head_id == "logits" else 5760}


def _request(request, profile):
    request = owned_json(request)
    fields = {"schema", "differences_from_predecessor", "package_binding", "head_schema",
              "head_metadata_sha256", "identity", "parameters_sha256", "expected_payload_sha256", "payload_bytes"}
    if type(request) is not dict or set(request) != fields or type(request["package_binding"]) is not dict:
        raise ValueError("REQUEST_FIELDS")
    try:
        graph_id = request["package_binding"]["graph_id"]
        package = load_numeric_packages()[graph_id]
        expected = make_head_request(package, request["head_schema"]["head"]["id"],
            identity=request["identity"], parameters_sha256=request["parameters_sha256"],
            expected_payload_sha256=request["expected_payload_sha256"])
        binding = profile["bindings"][graph_id]
    except (KeyError, TypeError, IndexError):
        raise ValueError("REQUEST_IDENTITY") from None
    if _canonical(request) != _canonical(expected):
        raise ValueError("REQUEST_IDENTITY")
    actual = expected["package_binding"]
    if (binding["package_id"] != actual["id"] or binding["package_schema"] != actual["schema"] or
            binding["package_version"] != actual["version"] or
            binding["package_sha256"] != actual["numeric_sha256"] or
            binding["graph_sha256"] != actual["graph_sha256"] or
            binding["head_metadata_sha256"] != expected["head_metadata_sha256"]):
        raise ValueError("SYNTHETIC_PACKAGE_BINDING")
    return expected


def _fixed_ascii(value):
    if type(value) is not str or not value or not value.isascii() or "\0" in value:
        raise ValueError("HEADER_ASCII")
    raw = value.encode("ascii")
    if len(raw) >= 64:
        raise ValueError("HEADER_ASCII_LENGTH")
    return raw + bytes(64 - len(raw))


def _header(request):
    identity = request["identity"]
    binding = request["package_binding"]
    head = request["head_schema"]["head"]
    header = bytearray(HEADER_BYTES)
    header[:8] = WIRE_MAGIC
    for offset, value in ((8, 1), (12, HEADER_BYTES), (16, request["payload_bytes"]),
            (20, 1 if head["id"] == "logits" else 2), (24, head["shape_chw"][0]),
            (28, head["shape_chw"][1]), (32, head["shape_chw"][2]), (36, int(identity["epoch"])),
            (48, int(identity["job_id"])), (52, int(identity["generation"])),
            (72, 1), (76, binding["version"]), (464, HEAD_SCHEMA_VERSION)):
        struct.pack_into("<I", header, offset, value)
    for offset, key in ((40, "frame_id"), (56, "lease_id"), (64, "candidate_id")):
        struct.pack_into("<Q", header, offset, int(identity[key]))
    for offset, value in ((80, ADAPTER_SCHEMA), (144, binding["schema"]), (208, binding["id"])):
        header[offset:offset + 64] = _fixed_ascii(value)
    for offset, value in ((272, binding["graph_sha256"]), (304, binding["numeric_sha256"]),
                         (336, PROFILE_SHA256), (368, request["head_metadata_sha256"]),
                         (400, request["parameters_sha256"]), (432, request["expected_payload_sha256"])):
        header[offset:offset + 32] = bytes.fromhex(value)
    return bytes(header)


def expected_wire_header(request, profile):
    """Trusted-caller header, supplied separately to the independent C reader."""
    profile = _profile(profile)
    return _header(_request(request, profile))


def _envelope(request, payload, profile):
    return {"schema": ADAPTER_SCHEMA, "version": 1, "scope": SCOPE,
            "differences_from_predecessor": owned_json(ENVELOPE_DIFFERENCES),
            "synthetic_profile_sha256": PROFILE_SHA256, "request": owned_json(request),
            "payload": {"encoding": "S32_LE_CHW", "byte_count": len(payload),
                        "sha256": hashlib.sha256(payload).hexdigest()},
            "admission": {"source": "PINNED_PACKAGE2_SYNTHETIC_FIXTURE",
                          "decoder_admission": profile["common_unit"]["decoder_admission"],
                          "common_unit": {"numerator": profile["common_unit"]["numerator"],
                                          "denominator": profile["common_unit"]["denominator"]},
                          "qualifies_package1": False},
            "preprocessing": PREPROCESSING}


@dataclass(frozen=True)
class RoiHeadPacket:
    envelope_json: bytes
    header: bytes
    payload: bytes

    @property
    def envelope(self):
        return json.loads(self.envelope_json)

    @property
    def wire(self):
        return self.header + self.payload


def read_packet(envelope, payload, *, expected_request, profile, scope):
    """Admit a complete packet or reject; no partial decode or unit inference."""
    _scope(scope)
    profile = _profile(profile)
    request = _request(expected_request, profile)
    if type(payload) is not bytes or len(payload) != request["payload_bytes"]:
        raise ValueError("PAYLOAD_LENGTH_OR_TYPE")
    if hashlib.sha256(payload).hexdigest() != request["expected_payload_sha256"]:
        raise ValueError("PAYLOAD_IDENTITY")
    expected = _envelope(request, payload, profile)
    if _canonical(envelope) != _canonical(expected):
        raise ValueError("ENVELOPE_IDENTITY")
    return RoiHeadPacket(_canonical(expected), _header(request), payload)


def _scores_payload(scores, shape):
    if type(scores) is not np.ndarray or scores.dtype.kind not in "iu" or scores.dtype.itemsize > 8:
        raise TypeError("SCORE_INTEGER_ARRAY_REQUIRED")
    if scores.shape != tuple(shape):
        raise ValueError("SCORE_SHAPE")
    snapshot = scores.copy()
    if not snapshot.size or int(snapshot.min()) < -(1 << 31) or int(snapshot.max()) >= 1 << 31:
        raise ValueError("SCORE_S32_RANGE")
    return snapshot.astype("<i4").tobytes(order="C")


@dataclass(frozen=True)
class PreparedRoiFrame:
    packets: object
    decodes: object
    state_stats: object


def _single_owner(method):
    @wraps(method)
    def call(self, *args, **kwargs):
        if not self._lock.acquire(blocking=False):
            raise RuntimeError("ADAPTER_CONCURRENT_ACCESS")
        try:
            return method(self, *args, **kwargs)
        finally:
            self._lock.release()
    return call


class SyntheticRoiAdapter:
    """Bounded synthetic frame wrapper, not a conductor or Package1 admission.

    Reserved frame and job IDs survive abort and epoch changes. History never
    evicts: capacity exhaustion rejects further frames. Caller owns genuine
    source/transaction authority; metadata hashes are not remote attestation.
    "Cold" describes this wrapper's publication state, not ROI neural state.
    """
    def __init__(self, profile, *, scope):
        _scope(scope)
        self._profile = _profile(profile)
        self._lock = Lock()
        self._frames = set()
        self._jobs = set()
        self._last_begun = None
        self._valid = False
        self._cold_reason = "cold_start"
        self._active = None
        self._requests = {}
        self._staged = {}
        self._prepared = None

    def _invalidate(self, reason):
        self._valid = False
        self._cold_reason = reason
        self._active = None
        self._requests = {}
        self._staged = {}
        self._prepared = None

    @_single_owner
    def abort(self, reason):
        if type(reason) is not str or not reason:
            raise ValueError("ABORT_REASON")
        self._invalidate(reason)

    @_single_owner
    def state_snapshot(self):
        return MappingProxyType({"valid": self._valid, "pending": self._active is not None,
            "cold_reason": self._cold_reason,
            "last_frame_id": None if self._last_begun is None else str(self._last_begun[1]),
            "epoch": None if self._last_begun is None else str(self._last_begun[0]),
            "retained_frame_ids": len(self._frames), "retained_job_ids": len(self._jobs)})

    @_single_owner
    def begin_frame(self, *, frame_id, epoch, requests):
        try:
            if self._active is not None:
                raise ValueError("PREVIOUS_FRAME_INCOMPLETE")
            frame = _decimal(frame_id, 64)
            epoch_number = _decimal(epoch, 32, nonzero=True)
            if type(requests) is not tuple or not 1 <= len(requests) <= 8:
                raise ValueError("FRAME_HEAD_SET")
            owned = [_request(request, self._profile) for request in requests]
            jobs = [int(request["identity"]["job_id"]) for request in owned]
            if any(request["identity"]["frame_id"] != frame_id or request["identity"]["epoch"] != epoch for request in owned):
                raise ValueError("FRAME_IDENTITY")
            if len(set(jobs)) != len(jobs) or any(job in self._jobs for job in jobs):
                raise ValueError("JOB_REPLAY")
            if frame in self._frames:
                raise ValueError("FRAME_REPLAY_ACROSS_EPOCHS")
            if len(self._frames) >= 1024 or len(self._jobs) + len(jobs) > 8192:
                raise ValueError("REPLAY_HISTORY_CAPACITY")
            reason = self._cold_reason if not self._valid else ""
            if self._last_begun is not None:
                old_epoch, old_frame = self._last_begun
                if epoch_number < old_epoch or (epoch_number == old_epoch and frame <= old_frame):
                    raise ValueError("FRAME_OR_EPOCH_REORDER")
                if epoch_number != old_epoch:
                    reason = "camera_epoch_changed"
                elif frame != old_frame + 1:
                    reason = "frame_gap"
            self._frames.add(frame)
            self._jobs.update(jobs)
            self._last_begun = (epoch_number, frame)
            self._valid = False
            self._active = {"frame_id": frame_id, "epoch": epoch, "cold_start": bool(reason),
                            "cold_reason": reason, "scope": SCOPE, "preprocessing": PREPROCESSING}
            self._cold_reason = reason
            self._requests = {request["identity"]["job_id"]: request for request in owned}
            self._staged = {}
            self._prepared = None
        except BaseException:
            self._invalidate("frame_admission_failed")
            raise

    def _job(self, job_id):
        if (type(job_id) is not str or self._active is None or self._prepared is not None or
                job_id not in self._requests or job_id in self._staged):
            raise ValueError("ACTIVE_UNSTAGED_JOB_REQUIRED")
        return self._requests[job_id]

    def _stage_scores(self, job_id, scores):
        request = self._job(job_id)
        payload = _scores_payload(scores, request["head_schema"]["head"]["shape_chw"])
        envelope = _envelope(request, payload, self._profile)
        self._staged[job_id] = read_packet(envelope, payload, expected_request=request,
                                          profile=self._profile, scope=SCOPE)

    @_single_owner
    def stage_scores(self, job_id, scores):
        try:
            self._stage_scores(job_id, scores)
        except BaseException:
            self._invalidate("head_rejected")
            raise

    @_single_owner
    def stage_packet(self, job_id, envelope, payload):
        try:
            request = self._job(job_id)
            self._staged[job_id] = read_packet(envelope, payload, expected_request=request,
                                              profile=self._profile, scope=SCOPE)
        except BaseException:
            self._invalidate("head_rejected")
            raise

    @_single_owner
    def stage_integer_result(self, job_id, model, result):
        """Bind the declared Gói1 tuple and expected payload, not infer job origin."""
        from .model import IntegerGraphModel, IntegerForwardResult
        try:
            request = self._job(job_id)
            binding = request["package_binding"]
            if type(model) is not IntegerGraphModel or type(result) is not IntegerForwardResult:
                raise TypeError("INTEGER_RESULT_TYPE")
            if (model.has_state or model.graph_id != binding["graph_id"] or
                    model.graph_sha256 != binding["graph_sha256"] or
                    model.package_sha256 != binding["numeric_sha256"] or
                    model.parameters_sha256 != request["parameters_sha256"]):
                raise ValueError("INTEGER_MODEL_BINDING")
            stats = result.state_stats
            if (stats["numeric_mode"] != "INTEGER_BIT_EXACT_SYNTHETIC_ONLY" or
                    stats["graph_sha256"] != model.graph_sha256 or
                    stats["package_sha256"] != model.package_sha256 or
                    stats["parameters_sha256"] != model.parameters_sha256 or
                    stats["trained_inference"] is not False or stats["hardware_qualified"] is not False):
                raise ValueError("INTEGER_RESULT_BINDING")
            head_id = request["head_schema"]["head"]["id"]
            if set(result.outputs) != {head_id}:
                raise ValueError("INTEGER_RESULT_HEAD_SET")
            self._stage_scores(job_id, result.outputs[head_id])
        except BaseException:
            self._invalidate("integer_result_rejected")
            raise

    @_single_owner
    def prepare_frame(self):
        try:
            if self._active is None or self._prepared is not None or set(self._staged) != set(self._requests):
                raise ValueError("FRAME_INCOMPLETE")
            decodes = {}
            for job_id, packet in self._staged.items():
                head = self._requests[job_id]["head_schema"]["head"]
                scores = np.frombuffer(packet.payload, dtype="<i4").reshape(head["shape_chw"])
                decodes[job_id] = decode_ctc_s32(scores) if head["id"] == "ctc_head" else decode_helmet_s32(scores)
            stats = {**self._active, "head_count": len(self._staged), "whole_frame_prepared": True}
            self._prepared = PreparedRoiFrame(MappingProxyType(dict(self._staged)),
                MappingProxyType(decodes), MappingProxyType(stats))
            return self._prepared
        except BaseException:
            self._invalidate("frame_prepare_failed")
            raise

    @_single_owner
    def commit(self, prepared, *, downstream_committed):
        if (type(downstream_committed) is not bool or not downstream_committed or
                self._prepared is None or prepared is not self._prepared or self._active is None):
            self._invalidate("frame_commit_rejected")
            raise ValueError("WHOLE_FRAME_DOWNSTREAM_COMMIT_REQUIRED")
        self._valid = True
        self._cold_reason = ""
        self._active = None
        self._requests = {}
        self._staged = {}
        self._prepared = None
        return prepared
