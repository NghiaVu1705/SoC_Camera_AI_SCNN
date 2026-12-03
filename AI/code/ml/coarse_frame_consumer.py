"""Owned FP32 coarse-frame completion under the development M1FC1 contract.

Contract appendix docs/data_models.md[287125:303387], SHA-256
820852e7728b3b7321a3f4973e289b362c2884e8e8a5e371cdafd3334b49e3b1.
M1FC1-A appendix[303387:305026], SHA-256
fd486318e71fd4b6a8c2578238ee95f7536006a4c6e8c9bd3219d07de29d0f9b.
This is not the C3 board bridge, measured visibility, or production admission.
The caller transfers exclusive model ownership and accepts every returned
terminal. Encoded-frame origin and model-state hashes remain declarations.
"""
from __future__ import annotations

from dataclasses import dataclass, replace
import hashlib
import json
import math
import sys
import threading
import time

import torch

from .model import FrameContext, ForwardResult, GraphModel, P4State
from .coarse_head_capture import capture_coarse_head_payloads
from .coarse_decode import (
    ALGORITHM, GRAPH_SHA256, MODEL_SHA256, PREPROCESSING_ID, PROFILE_SCHEMA,
    DecodeContext, DecodeHold, DecodeProfile, DecodedFrame, DeclaredContext,
    FrameIdentity, FrameTransform, HeadPacket, ModelIdentity, Rational,
    decode_coarse_fp32_candidates,
)


CAPTURE_SHA256 = "5877c75f1b7ee083c5e92afebdc50fd1e7d416c2da7449720482967f62930bb4"
DECODER_SHA256 = "3753cd0d78d7023bb4770b5521d91c11425236244c6e763003d5ebc48dbd5c5a"
NUMERIC_ID = "FP32_RELAXATION_M1G1_P4_1"
PUBLICATION_SCHEMA = "EITS_NEXT_COARSE_FRAME_PUBLICATION_1"
PUBLICATION_SCOPE = "FP32_DEVELOPMENT_LOCAL_ONLY"
DEVELOPMENT_MANIFEST_SCHEMA = "EITS_COARSE_DEVELOPMENT_SOURCE_TUPLE_1"
DEVELOPMENT_NUMERIC_ID = "FP32_RELAXATION_CURRENT_SOURCE_DEMO_1"
DEVELOPMENT_SCOPE = "FP32_CURRENT_SOURCE_DEMO_NOT_HISTORICAL_EVIDENCE"
_MAX = (1 << 63) - 1
_DEADLINE_NS = 100_000_000
_INPUT_BYTES = 2_949_120
_QUEUE_CAPACITY = 2


@dataclass(frozen=True, slots=True)
class ConsumerBinding:
    instance_id: str
    graph_sha256: str
    model_source_sha256: str
    capture_source_sha256: str
    decoder_source_sha256: str
    consumer_source_sha256: str
    parameters_sha256: str
    numeric_id: str


def snapshot_development_manifest(owned_model):
    """Record the current on-disk source tuple and exact CPU FP32 model state.

    Callers save the returned JSON-domain record with their new demo evidence,
    then pass it explicitly to ``from_development_manifest``. This never edits
    historical constants, configs or receipts. A fresh process is required after
    editing model sources: these file hashes are not an attestation of arbitrary
    already-loaded Python code. The frozen graph/head wire layouts still apply.
    """
    from pathlib import Path
    from .graphs import frozen_graph_snapshot

    _exact(owned_model, GraphModel, "TYPE_MODEL")
    frozen_graph_snapshot(owned_model.graph)
    if sys.byteorder != "little":
        raise ValueError("DEVELOPMENT_LITTLE_ENDIAN_REQUIRED")
    root = Path(__file__).resolve().parents[2]
    paths = ("configs/research_graphs.json", "software/ml/graphs.py",
             "software/ml/model.py", "software/ml/coarse_head_capture.py",
             "software/ml/coarse_decode.py", "software/ml/coarse_frame_consumer.py")
    sources = {path: hashlib.sha256((root / path).read_bytes()).hexdigest() for path in paths}
    if (sources[paths[0]] != GRAPH_SHA256 or owned_model.graph_sha256 != GRAPH_SHA256
            or owned_model.graph_id != "perception_coarse"):
        raise ValueError("DEVELOPMENT_GRAPH_IDENTITY")
    state = hashlib.sha256(b"EITS_CPU_FP32_STATE_DICT_LE_1\n")
    for name, tensor in sorted(owned_model.state_dict().items()):
        if (type(tensor) is not torch.Tensor or tensor.dtype != torch.float32
                or tensor.device.type != "cpu" or tensor.layout != torch.strided
                or not bool(torch.isfinite(tensor).all())):
            raise ValueError("DEVELOPMENT_PARAMETER_METADATA")
        header = json.dumps({"name": name, "shape": list(tensor.shape), "dtype": "FP32_LE"},
                            sort_keys=True, separators=(",", ":")).encode("utf-8")
        raw = tensor.detach().contiguous().numpy().tobytes(order="C")
        state.update(len(header).to_bytes(8, "little"))
        state.update(header)
        state.update(len(raw).to_bytes(8, "little"))
        state.update(raw)
    if sources != {path: hashlib.sha256((root / path).read_bytes()).hexdigest() for path in paths}:
        raise ValueError("DEVELOPMENT_SOURCE_CHANGED_DURING_SNAPSHOT")
    return {"schema": DEVELOPMENT_MANIFEST_SCHEMA, "scope": DEVELOPMENT_SCOPE,
            "numeric_id": DEVELOPMENT_NUMERIC_ID, "sources": sources,
            "parameters_sha256": state.hexdigest()}


def _development_manifest_json(manifest):
    """Own a plain JSON snapshot; reject unknown fields through exact comparison."""
    if type(manifest) is not dict:
        raise ValueError("DEVELOPMENT_MANIFEST_TYPE")
    try:
        return json.dumps(manifest, sort_keys=True, separators=(",", ":"), allow_nan=False)
    except (TypeError, ValueError):
        raise ValueError("DEVELOPMENT_MANIFEST_JSON") from None


@dataclass(frozen=True, slots=True)
class CoarseFrameRequest:
    generation: int
    context: DecodeContext
    eof_ns: int


@dataclass(frozen=True, slots=True)
class PublicationToken:
    binding: ConsumerBinding
    generation: int
    sequence: int
    frame: FrameIdentity


@dataclass(frozen=True, slots=True)
class TerminalPublication:
    schema: str
    scope: str
    token: PublicationToken
    request: CoarseFrameRequest
    profile: DecodeProfile
    disposition: str
    stage: str
    reason: str
    decode: DecodedFrame | DecodeHold | None
    input_sha256: str | None
    transform_sha256: str | None
    head_sha256: tuple[str, str] | None
    missing_frames: int
    cold_reason: str
    prior_state_identity: tuple[str, int, int] | None
    temporal_disposition: str
    publication_location: str
    dispatch_sample_ns: int | None
    finalization_sample_ns: int | None
    deadline_ns: int
    result_timeliness: str
    visibility_measurement: str


@dataclass(frozen=True, slots=True)
class AckDisposition:
    status: str
    reason: str


@dataclass(frozen=True, slots=True)
class ResetDisposition:
    status: str
    generation: int
    reason: str


@dataclass(frozen=True, slots=True)
class ConsumerStatus:
    epoch: str
    generation: int
    next_sequence: int
    last_frame_id: int | None
    last_pts_ns: int | None
    queued: int
    attempts: int
    forwards: int
    returned_only: int
    missing_frames: int
    temporal_valid: bool
    poisoned: bool


class ConsumerFault(RuntimeError):
    """An unexpected pipeline failure with an already installed terminal."""

    def __init__(self, publication: TerminalPublication) -> None:
        if type(publication) is not TerminalPublication:
            raise TypeError("TYPE_PUBLICATION")
        super().__init__("CONSUMER_FAULT")
        self.publication = publication


@dataclass(frozen=True, slots=True)
class _Snapshot:
    queue: tuple[TerminalPublication, ...]
    state: P4State | None
    epoch: str
    generation: int
    next_sequence: int
    last_frame_id: int | None
    last_pts_ns: int | None
    attempts: int
    forwards: int
    returned_only: int
    missing_frames: int
    last_clock_ns: int | None


@dataclass(slots=True)
class _Attempt:
    """Private reservation metadata; no borrowed heads or input storage."""
    old: _Snapshot
    request: CoarseFrameRequest
    token: PublicationToken
    location: str
    last_frame_id: int | None
    last_pts_ns: int | None
    missing: int
    total_missing: int
    prior: tuple[str, int, int] | None
    cold_reason: str
    fallback: TerminalPublication
    stage: str = "ADMISSION"
    forwarded: bool = False
    dispatch: int | None = None
    final_sample: int | None = None
    last_clock: int | None = None
    clock_fault: bool = False
    proven_late: bool = False
    input_sha: str | None = None
    transform_sha: str | None = None
    head_sha: tuple[str, str] | None = None
    decoded: DecodedFrame | DecodeHold | None = None


def _exact(value, cls, code):
    if type(value) is not cls:
        raise TypeError(code)


def _record(value, cls, names, code):
    _exact(value, cls, code)
    for name in names:
        try:
            object.__getattribute__(value, name)
        except AttributeError:
            raise ValueError(code) from None


def _integer(value, lower, upper, code):
    _exact(value, int, code)
    if not lower <= value <= upper:
        raise ValueError(code)


def _text(value, code):
    _exact(value, str, code)
    if not value or len(value) > 128 or "\0" in value:
        raise ValueError(code)
    try:
        length = len(value.encode("utf-8"))
    except UnicodeEncodeError:
        raise ValueError(code) from None
    if length > 128:
        raise ValueError(code)


def _sha(value, code):
    _exact(value, str, code)
    if len(value) != 64 or any(c not in "0123456789abcdef" for c in value):
        raise ValueError(code)


def _rational(value, upper, code):
    _record(value, Rational, ("numerator", "denominator"), code)
    _integer(value.numerator, 0, upper, code)
    _integer(value.denominator, 1, upper, code)
    if math.gcd(value.numerator, value.denominator) != 1:
        raise ValueError(code)


def _binding_domain(value):
    _record(value, ConsumerBinding, (
        "instance_id", "graph_sha256", "model_source_sha256", "capture_source_sha256",
        "decoder_source_sha256", "consumer_source_sha256", "parameters_sha256", "numeric_id",
    ), "TYPE_BINDING")
    _text(value.instance_id, "BINDING_INSTANCE")
    for name in ("graph_sha256", "model_source_sha256", "capture_source_sha256",
                 "decoder_source_sha256", "consumer_source_sha256", "parameters_sha256"):
        _sha(getattr(value, name), "BINDING_SHA")
    _text(value.numeric_id, "BINDING_NUMERIC")


def _frame_domain(value):
    _record(value, FrameIdentity, (
        "opaque_id", "encoded_frame_sha256", "input_fp32_sha256", "preprocessing_id", "context",
    ), "TYPE_FRAME")
    _text(value.opaque_id, "FRAME_OPAQUE")
    _sha(value.encoded_frame_sha256, "FRAME_ENCODED_SHA")
    _sha(value.input_fp32_sha256, "FRAME_INPUT_SHA")
    _text(value.preprocessing_id, "FRAME_PREPROCESSING")
    context = value.context
    _record(context, DeclaredContext, (
        "epoch", "frame_id", "pts_ns", "expected_frame_step", "max_gap_ns", "reset_reason",
    ), "TYPE_DECLARED_CONTEXT")
    _text(context.epoch, "CONTEXT_EPOCH")
    _integer(context.frame_id, 0, _MAX, "CONTEXT_FRAME")
    _integer(context.pts_ns, 0, _MAX, "CONTEXT_PTS")
    _integer(context.expected_frame_step, 1, _MAX, "CONTEXT_STEP")
    if context.max_gap_ns is not None:
        _integer(context.max_gap_ns, 1, _MAX, "CONTEXT_GAP")
    if context.reset_reason is not None:
        _text(context.reset_reason, "CONTEXT_RESET")


def _request_domain(value):
    _record(value, CoarseFrameRequest, ("generation", "context", "eof_ns"), "TYPE_REQUEST")
    _integer(value.generation, 0, _MAX, "REQUEST_GENERATION")
    _integer(value.eof_ns, 0, _MAX - _DEADLINE_NS, "REQUEST_EOF")
    context = value.context
    _record(context, DecodeContext, ("model", "frame", "transform"), "TYPE_DECODE_CONTEXT")
    model = context.model
    _record(model, ModelIdentity, (
        "graph_sha256", "model_source_sha256", "parameters_sha256",
    ), "TYPE_MODEL_IDENTITY")
    for name in ("graph_sha256", "model_source_sha256", "parameters_sha256"):
        _sha(getattr(model, name), "MODEL_IDENTITY_SHA")
    _frame_domain(context.frame)
    transform = context.transform
    _record(transform, FrameTransform, (
        "opaque_id", "frame_sha256", "raw_width", "raw_height", "resized_width",
        "resized_height", "pad_left", "pad_top", "pad_right", "pad_bottom", "scale_x", "scale_y",
    ), "TYPE_TRANSFORM")
    _text(transform.opaque_id, "TRANSFORM_OPAQUE")
    _sha(transform.frame_sha256, "TRANSFORM_FRAME_SHA")
    for name in ("raw_width", "raw_height"):
        _integer(getattr(transform, name), 1, 8192, "TRANSFORM_RAW_SIZE")
    if transform.raw_width * transform.raw_height > 67_108_864:
        raise ValueError("TRANSFORM_RAW_AREA")
    for name in ("resized_width", "resized_height", "pad_left", "pad_top",
                 "pad_right", "pad_bottom"):
        _integer(getattr(transform, name), 0, 8192, "TRANSFORM_LAYOUT")
    _rational(transform.scale_x, 8192, "TRANSFORM_SCALE_X")
    _rational(transform.scale_y, 8192, "TRANSFORM_SCALE_Y")


def _profile_domain(value):
    _record(value, DecodeProfile, (
        "schema", "algorithm", "vehicle_logit_threshold", "motorcycle_logit_threshold",
        "rider_logit_threshold", "head_logit_threshold", "nms_iou", "max_selected",
    ), "TYPE_PROFILE")
    _exact(value.schema, str, "PROFILE_SCHEMA")
    _exact(value.algorithm, str, "PROFILE_ALGORITHM")
    if value.schema != PROFILE_SCHEMA or value.algorithm != ALGORITHM:
        raise ValueError("PROFILE_IDENTITY")
    for name in ("vehicle_logit_threshold", "motorcycle_logit_threshold",
                 "rider_logit_threshold", "head_logit_threshold"):
        number = getattr(value, name)
        _exact(number, float, "PROFILE_THRESHOLD")
        if not math.isfinite(number):
            raise ValueError("PROFILE_THRESHOLD")
    _rational(value.nms_iou, 1_000_000, "PROFILE_IOU")
    if value.nms_iou.numerator > value.nms_iou.denominator:
        raise ValueError("PROFILE_IOU")
    _integer(value.max_selected, 1, 1024, "PROFILE_CAP")


def _transform_digest(transform):
    wire = {name: getattr(transform, name) for name in (
        "opaque_id", "frame_sha256", "raw_width", "raw_height", "resized_width",
        "resized_height", "pad_left", "pad_top", "pad_right", "pad_bottom",
    )}
    for name in ("scale_x", "scale_y"):
        ratio = getattr(transform, name)
        wire[name] = {"numerator": ratio.numerator, "denominator": ratio.denominator}
    raw = json.dumps(wire, ensure_ascii=False, sort_keys=True,
                     separators=(",", ":"), allow_nan=False).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def _half_up(numerator, denominator):
    quotient, remainder = divmod(numerator, denominator)
    return quotient + (2 * remainder >= denominator)


def _transform_matches(transform):
    if 640 * transform.raw_height <= 384 * transform.raw_width:
        width = 640
        height = _half_up(640 * transform.raw_height, transform.raw_width)
    else:
        width = _half_up(384 * transform.raw_width, transform.raw_height)
        height = 384
    if not width or not height:
        return False
    left, top = (640 - width) // 2, (384 - height) // 2
    if (transform.resized_width, transform.resized_height, transform.pad_left,
        transform.pad_top, transform.pad_right, transform.pad_bottom) != (
            width, height, left, top, 640 - width - left, 384 - height - top):
        return False
    for ratio, numerator, denominator in (
        (transform.scale_x, width, transform.raw_width),
        (transform.scale_y, height, transform.raw_height),
    ):
        divisor = math.gcd(numerator, denominator)
        if (ratio.numerator, ratio.denominator) != (numerator // divisor, denominator // divisor):
            return False
    return True


def _state_identity(state):
    if state is None or state.epoch is None or state.frame_id is None or state.pts_ns is None:
        return None
    return state.epoch, state.frame_id, state.pts_ns


def _invalid_state(state, reason):
    identity = _state_identity(state)
    if identity is None:
        return P4State(invalid_reason=reason)
    return P4State(None, False, *identity, reason, False)


def _pending_state(state, context):
    if (type(state) is not P4State or state.valid is not False or state.complete is not True
            or type(state.epoch) is not str or type(state.frame_id) is not int
            or type(state.pts_ns) is not int or type(state.invalid_reason) is not str
            or state.invalid_reason != "awaiting_frame_commit"
            or _state_identity(state) != (context.epoch, context.frame_id, context.pts_ns)):
        raise ValueError("PENDING_STATE_IDENTITY")
    tensor = state.membrane
    if type(tensor) is not torch.Tensor:
        raise TypeError("PENDING_STATE_TYPE")
    if (tensor.dtype != torch.float32 or tensor.device.type != "cpu"
            or tensor.layout != torch.strided or tuple(tensor.shape) != (1, 64, 24, 40)
            or tensor.requires_grad or torch.Tensor.is_conj(tensor)
            or torch.Tensor.is_neg(tensor)):
        raise ValueError("PENDING_STATE_METADATA")
    if not bool(torch.isfinite(tensor).all()):
        raise ValueError("PENDING_STATE_NONFINITE")


class CoarseFrameConsumer:
    """Single-owner queue and local temporal state, published as one snapshot."""

    @classmethod
    def from_development_manifest(cls, owned_model, manifest, profile, epoch, max_gap_ns,
                                  *, instance_id):
        """Opt in to a coherent current-source demo, with a separately named scope."""
        recorded = _development_manifest_json(manifest)
        actual = snapshot_development_manifest(owned_model)
        if recorded != _development_manifest_json(actual):
            raise ValueError("DEVELOPMENT_MANIFEST_MISMATCH")
        sources = actual["sources"]
        binding = ConsumerBinding(instance_id, sources["configs/research_graphs.json"],
            sources["software/ml/model.py"], sources["software/ml/coarse_head_capture.py"],
            sources["software/ml/coarse_decode.py"], sources["software/ml/coarse_frame_consumer.py"],
            actual["parameters_sha256"], DEVELOPMENT_NUMERIC_ID)
        return cls(owned_model, binding, profile, epoch, max_gap_ns,
                   development_manifest=actual)

    def __init__(self, owned_model, binding, profile, epoch, max_gap_ns,
                 *, development_manifest=None):
        _binding_domain(binding)
        _profile_domain(profile)
        _text(epoch, "EPOCH")
        if max_gap_ns is not None:
            _integer(max_gap_ns, 1, _MAX, "MAX_GAP")
        self._development_manifest = None
        self.development_manifest_json = None
        if development_manifest is not None:
            actual = snapshot_development_manifest(owned_model)
            recorded = _development_manifest_json(development_manifest)
            sources = actual["sources"]
            if (recorded != _development_manifest_json(actual)
                    or binding.graph_sha256 != sources["configs/research_graphs.json"]
                    or binding.model_source_sha256 != sources["software/ml/model.py"]
                    or binding.capture_source_sha256 != sources["software/ml/coarse_head_capture.py"]
                    or binding.decoder_source_sha256 != sources["software/ml/coarse_decode.py"]
                    or binding.consumer_source_sha256 != sources["software/ml/coarse_frame_consumer.py"]
                    or binding.parameters_sha256 != actual["parameters_sha256"]
                    or binding.numeric_id != DEVELOPMENT_NUMERIC_ID):
                raise ValueError("DEVELOPMENT_MANIFEST_MISMATCH")
            self._development_manifest = recorded
            self.development_manifest_json = recorded
        elif (binding.graph_sha256 != GRAPH_SHA256 or binding.model_source_sha256 != MODEL_SHA256
                or binding.capture_source_sha256 != CAPTURE_SHA256
                or binding.decoder_source_sha256 != DECODER_SHA256
                or binding.numeric_id != NUMERIC_ID):
            raise ValueError("BINDING_IDENTITY")
        _exact(owned_model, GraphModel, "TYPE_MODEL")
        if (owned_model.graph_id != "perception_coarse" or owned_model.graph_sha256 != GRAPH_SHA256
                or owned_model.has_state is not True or owned_model.training is not False):
            raise ValueError("MODEL_IDENTITY")
        for module in owned_model.modules():
            if module.training is not False:
                raise ValueError("MODEL_EVAL")
            for name in ("_forward_hooks", "_forward_pre_hooks", "_backward_hooks", "_backward_pre_hooks"):
                if getattr(module, name, None):
                    raise ValueError("MODEL_HOOKS")
        for tensor in owned_model.parameters():
            if type(tensor) is not torch.nn.Parameter:
                raise TypeError("MODEL_PARAMETER_TYPE")
            if tensor.dtype != torch.float32 or tensor.device.type != "cpu":
                raise ValueError("MODEL_PARAMETER_METADATA")
        for tensor in owned_model.buffers():
            if type(tensor) is not torch.Tensor:
                raise TypeError("MODEL_BUFFER_TYPE")
            if tensor.dtype != torch.float32 or tensor.device.type != "cpu":
                raise ValueError("MODEL_BUFFER_METADATA")
        self._model = owned_model
        self._binding = binding
        self._profile = profile
        self._max_gap_ns = max_gap_ns
        self._owner = threading.get_ident()
        self._busy = False
        self._poisoned = False
        self._snapshot = _Snapshot((), None, epoch, 0, 0, None, None, 0, 0, 0, 0, None)

    def _enter(self, *, allow_poisoned=False):
        if threading.get_ident() != self._owner:
            raise RuntimeError("CONSUMER_THREAD")
        if self._busy:
            raise RuntimeError("CONSUMER_REENTRY")
        if self._poisoned and not allow_poisoned:
            raise RuntimeError("CONSUMER_POISONED")
        self._busy = True

    def _add(self, value, increment):
        if value > _MAX - increment:
            self._poisoned = True
            raise RuntimeError("CONSUMER_OVERFLOW")
        return value + increment

    def _reserve(self, request):
        old = self._snapshot
        next_sequence = self._add(old.next_sequence, 1)
        self._add(old.attempts, 1)
        self._add(old.forwards, 1)
        location = "RETURN_ONLY" if len(old.queue) == _QUEUE_CAPACITY else "QUEUE"
        if location == "RETURN_ONLY":
            self._add(old.returned_only, 1)
        frame = request.context.frame
        context = frame.context
        last_frame, last_pts, missing = old.last_frame_id, old.last_pts_ns, 0
        current = request.generation == old.generation and context.epoch == old.epoch
        if current and (last_frame is None or context.frame_id > last_frame):
            if last_frame is not None:
                missing = context.frame_id - last_frame - 1
            last_frame, last_pts = context.frame_id, context.pts_ns
        total_missing = self._add(old.missing_frames, missing)
        cold = context.reset_reason or ""
        if not cold and current and missing:
            cold = "missing_source_frame"
        if not cold and current and old.last_pts_ns is not None:
            if context.pts_ns <= old.last_pts_ns:
                cold = "PTS_discontinuity"
            elif self._max_gap_ns is not None and context.pts_ns - old.last_pts_ns > self._max_gap_ns:
                cold = "PTS_gap"
        if not cold and (old.state is None or not old.state.valid):
            cold = "cold_start" if old.state is None else old.state.invalid_reason
        token = PublicationToken(self._binding, old.generation, old.next_sequence, frame)
        prior = _state_identity(old.state)
        fallback = TerminalPublication(
            PUBLICATION_SCHEMA, (DEVELOPMENT_SCOPE if self._development_manifest is not None
                                 else PUBLICATION_SCOPE), token, request, self._profile,
            "FAULT", "ADMISSION", "UNEXPECTED_EXCEPTION", None, None, None, None,
            missing, cold, prior, "INVALIDATED", location, None, None,
            request.eof_ns + _DEADLINE_NS, "UNQUALIFIED", "NOT_MEASURED",
        )
        # The reservation is private. No queue entry or globally usable state
        # changes until a completely prepared snapshot is installed.
        attempt = _Attempt(old, request, token, location, last_frame, last_pts,
                           missing, total_missing, prior, cold, fallback,
                           last_clock=old.last_clock_ns)
        assert next_sequence == token.sequence + 1
        return attempt

    def _sample(self, attempt, *, final):
        value = time.monotonic_ns()
        if type(value) is not int or not 0 <= value <= _MAX:
            attempt.clock_fault = True
            value = None
        if final:
            attempt.final_sample = value
        else:
            attempt.dispatch = value
        if value is None:
            return
        if (value < attempt.request.eof_ns
                or (attempt.last_clock is not None and value < attempt.last_clock)):
            attempt.clock_fault = True
        else:
            attempt.last_clock = value
        if value > attempt.request.eof_ns + _DEADLINE_NS:
            attempt.proven_late = True

    def _binding_reason(self, attempt):
        request = attempt.request
        context = request.context
        frame = context.frame
        declared = frame.context
        expected_model = ModelIdentity(self._binding.graph_sha256, self._binding.model_source_sha256,
                                       self._binding.parameters_sha256)
        if context.model != expected_model:
            return "MODEL_BINDING"
        if request.generation != attempt.old.generation:
            return "GENERATION_BINDING"
        if declared.epoch != attempt.old.epoch:
            return "EPOCH_BINDING"
        if (declared.expected_frame_step != 1 or declared.max_gap_ns != self._max_gap_ns
                or frame.preprocessing_id != PREPROCESSING_ID):
            return "CONTEXT_POLICY"
        transform = context.transform
        if transform.opaque_id != frame.opaque_id or transform.frame_sha256 != frame.encoded_frame_sha256:
            return "TRANSFORM_FRAME_BINDING"
        if not _transform_matches(transform):
            return "TRANSFORM_FORMULA"
        return ""

    def _pipeline(self, attempt, input_fp32):
        request = attempt.request
        declared = request.context.frame.context
        if self._development_manifest is not None:
            attempt.stage = "DEVELOPMENT_BINDING"
            if self._development_manifest != _development_manifest_json(
                    snapshot_development_manifest(self._model)):
                raise ValueError("DEVELOPMENT_MANIFEST_MISMATCH")
        attempt.stage = "MATERIALIZE"
        backing = bytearray(input_fp32)
        tensor = torch.frombuffer(backing, dtype=torch.float32).reshape(1, 3, 384, 640)
        frame = FrameContext(declared.epoch, declared.frame_id, declared.pts_ns,
                             declared.expected_frame_step, declared.max_gap_ns, declared.reset_reason)
        prior = attempt.old.state
        if attempt.cold_reason:
            prior = _invalid_state(prior, attempt.cold_reason)
        with torch.no_grad():
            attempt.stage = "FORWARD"
            attempt.forwarded = True
            result = GraphModel.forward(self._model, tensor, state=prior, frame=frame)
            if type(result) is not ForwardResult or type(result.outputs) is not dict:
                raise TypeError("FORWARD_RESULT_TYPE")
            if len(result.outputs) != 2 or set(result.outputs) != {"vehicle_head", "rider_head"}:
                raise ValueError("FORWARD_HEADS")
            _pending_state(result.state, declared)
            attempt.stage = "CAPTURE"
            vehicle, rider = capture_coarse_head_payloads(
                result.outputs["vehicle_head"], result.outputs["rider_head"])
            if type(vehicle) is not bytes or type(rider) is not bytes:
                raise TypeError("CAPTURE_PAYLOAD_TYPE")
            if len(vehicle) != 122_880 or len(rider) != 798_720:
                raise ValueError("CAPTURE_PAYLOAD_LENGTH")
            attempt.head_sha = hashlib.sha256(vehicle).hexdigest(), hashlib.sha256(rider).hexdigest()
            vehicle_packet = HeadPacket("vehicle_head", (8, 48, 80), "FP32_LE_CHW",
                                        request.context.model, request.context.frame,
                                        attempt.transform_sha, attempt.head_sha[0], vehicle)
            rider_packet = HeadPacket("rider_head", (13, 96, 160), "FP32_LE_CHW",
                                      request.context.model, request.context.frame,
                                      attempt.transform_sha, attempt.head_sha[1], rider)
            attempt.stage = "DECODE"
            if self._development_manifest is None:
                decoded = decode_coarse_fp32_candidates(vehicle_packet, rider_packet,
                                                        request.context, self._profile)
            else:
                decoded = decode_coarse_fp32_candidates(vehicle_packet, rider_packet,
                    request.context, self._profile,
                    development_model_identity=ModelIdentity(self._binding.graph_sha256,
                        self._binding.model_source_sha256, self._binding.parameters_sha256))
            if type(decoded) not in (DecodedFrame, DecodeHold):
                raise TypeError("DECODE_RESULT_TYPE")
            attempt.decoded = decoded
            if type(decoded) is DecodeHold:
                return "DECODE_HOLD", decoded.stage, decoded.code, None
            if decoded.context != request.context or decoded.profile != self._profile:
                raise ValueError("DECODE_RESULT_BINDING")
            if decoded.payload_sha256 != attempt.head_sha or len(decoded.ledger) > 1024:
                raise ValueError("DECODE_RESULT_BOUNDS")
            if decoded.status == "ALL_GEOMETRY_REJECTED":
                return "GEOMETRY_REJECTED", "DECODE", "ALL_GEOMETRY_REJECTED", None
            if decoded.status not in ("CANDIDATES", "EMPTY"):
                raise ValueError("DECODE_RESULT_STATUS")
            # Owned downstream completion now exists in reserved private storage.
            # commit() returns a tentative object; it is not externally usable.
            attempt.stage = "COMMIT"
            membrane = torch.Tensor.clone(result.state.membrane)
            candidate = P4State(membrane, False, declared.epoch, declared.frame_id,
                                declared.pts_ns, "awaiting_frame_commit", True)
            candidate = P4State.commit(candidate, detach=True)
            if (type(candidate) is not P4State or candidate.valid is not True
                    or type(candidate.epoch) is not str or type(candidate.frame_id) is not int
                    or type(candidate.pts_ns) is not int or type(candidate.invalid_reason) is not str
                    or candidate.complete is not True or candidate.invalid_reason != ""
                    or _state_identity(candidate) != (declared.epoch, declared.frame_id, declared.pts_ns)):
                raise ValueError("COMMITTED_STATE_IDENTITY")
            if type(candidate.membrane) is not torch.Tensor:
                raise TypeError("COMMITTED_STATE_TYPE")
            if candidate.membrane is result.state.membrane:
                raise ValueError("COMMITTED_STATE_ALIAS")
            return (("DECODED", "DECODE", "CANDIDATES", candidate) if decoded.status == "CANDIDATES"
                    else ("COMPLETED_EMPTY", "DECODE", "EMPTY", candidate))

    def _make_publication(self, attempt, disposition, stage, reason, state):
        return replace(
            attempt.fallback, disposition=disposition, stage=stage, reason=reason,
            decode=attempt.decoded, input_sha256=attempt.input_sha,
            transform_sha256=attempt.transform_sha, head_sha256=attempt.head_sha,
            temporal_disposition="COMMITTED_LOCAL" if state is not None else "INVALIDATED",
            dispatch_sample_ns=attempt.dispatch, finalization_sample_ns=attempt.final_sample,
            result_timeliness="PROVEN_LATE" if attempt.proven_late else "UNQUALIFIED",
        )

    def _make_snapshot(self, attempt, publication, state):
        old = attempt.old
        queue = old.queue + (publication,) if attempt.location == "QUEUE" else old.queue
        if len(queue) > _QUEUE_CAPACITY:
            raise ValueError("QUEUE_CAPACITY")
        next_state = state if state is not None else _invalid_state(old.state, publication.reason)
        return _Snapshot(queue, next_state, old.epoch, old.generation, old.next_sequence + 1,
                         attempt.last_frame_id, attempt.last_pts_ns, old.attempts + 1,
                         old.forwards + int(attempt.forwarded),
                         old.returned_only + int(attempt.location == "RETURN_ONLY"),
                         attempt.total_missing, attempt.last_clock)

    def _failure(self, attempt):
        # This second preparation path intentionally does not call the normal
        # publication/snapshot helpers. Failure here is catastrophic fail-stop.
        try:
            publication = replace(
                attempt.fallback, disposition="CLOCK_FAULT" if attempt.clock_fault else "FAULT",
                reason="CLOCK_DOMAIN" if attempt.clock_fault else "UNEXPECTED_EXCEPTION",
                stage=attempt.stage, decode=attempt.decoded,
                input_sha256=attempt.input_sha, transform_sha256=attempt.transform_sha,
                head_sha256=attempt.head_sha, dispatch_sample_ns=attempt.dispatch,
                finalization_sample_ns=attempt.final_sample,
                result_timeliness="PROVEN_LATE" if attempt.proven_late else "UNQUALIFIED",
            )
            old = attempt.old
            queue = old.queue + (publication,) if attempt.location == "QUEUE" else old.queue
            prepared = _Snapshot(
                queue, _invalid_state(old.state, publication.reason), old.epoch,
                old.generation, old.next_sequence + 1, attempt.last_frame_id,
                attempt.last_pts_ns, old.attempts + 1, old.forwards + int(attempt.forwarded),
                old.returned_only + int(attempt.location == "RETURN_ONLY"),
                attempt.total_missing, attempt.last_clock,
            )
            outcome = publication, ConsumerFault(publication)
            self._snapshot = prepared
            return outcome
        except BaseException:
            self._poisoned = True
            raise

    def _consume(self, request, input_fp32):
        try:
            attempt = self._reserve(request)
        except BaseException:
            self._poisoned = True
            raise
        failed = False
        try:
            attempt.stage = "CLOCK"
            self._sample(attempt, final=False)
            state = None
            if attempt.location == "RETURN_ONLY":
                disposition, stage, reason = "OVERLOAD", "ADMISSION", "QUEUE_FULL"
            else:
                attempt.stage = "BINDING"
                binding_reason = self._binding_reason(attempt)
                declared = request.context.frame.context
                last = attempt.old.last_frame_id
                if binding_reason:
                    disposition, stage, reason = "BINDING_FAULT", "BINDING", binding_reason
                elif last is not None and declared.frame_id == last:
                    disposition, stage, reason = "DUPLICATE_LAST", "ADMISSION", "DUPLICATE_LAST"
                elif last is not None and declared.frame_id < last:
                    disposition, stage, reason = (
                        "REORDERED_OR_OLDER_DUPLICATE", "ADMISSION", "REORDERED_OR_OLDER_DUPLICATE")
                else:
                    attempt.stage = "INPUT"
                    attempt.input_sha = hashlib.sha256(input_fp32).hexdigest()
                    attempt.transform_sha = _transform_digest(request.context.transform)
                    if attempt.input_sha != request.context.frame.input_fp32_sha256:
                        disposition, stage, reason = "INPUT_FAULT", "INPUT", "INPUT_SHA"
                    elif sys.byteorder != "little":
                        disposition, stage, reason = "INPUT_FAULT", "INPUT", "BYTEORDER"
                    elif attempt.clock_fault:
                        disposition, stage, reason = "CLOCK_FAULT", "CLOCK", "CLOCK_DOMAIN"
                    elif attempt.proven_late:
                        disposition, stage, reason = "LATE", "CLOCK", "DEADLINE"
                    else:
                        disposition, stage, reason, state = self._pipeline(attempt, input_fp32)
            attempt.stage = "FINALIZE_CLOCK"
            self._sample(attempt, final=True)
            if attempt.clock_fault:
                state = None
                disposition, stage, reason = "CLOCK_FAULT", "CLOCK", "CLOCK_DOMAIN"
            if attempt.proven_late:
                state = None
                if disposition in ("DECODED", "COMPLETED_EMPTY"):
                    disposition, stage, reason = "LATE", "CLOCK", "DEADLINE"
            attempt.stage = "PUBLICATION"
            publication = self._make_publication(attempt, disposition, stage, reason, state)
            attempt.stage = "SNAPSHOT"
            prepared = self._make_snapshot(attempt, publication, state)
            outcome = publication, None
            # The sole exposure point for result and globally usable local P4.
            self._snapshot = prepared
        except Exception:
            failed = True
        except BaseException:
            self._poisoned = True
            raise
        if failed:
            outcome = self._failure(attempt)
        return outcome

    def consume(self, request, input_fp32, /):
        self._enter()
        try:
            _request_domain(request)
            _exact(input_fp32, bytes, "TYPE_INPUT")
            if len(input_fp32) != _INPUT_BYTES:
                raise ValueError("INPUT_LENGTH")
            publication, fault = self._consume(request, input_fp32)
        finally:
            self._busy = False
        # Raise outside the caught pipeline exception and its tensor-bearing
        # traceback. The fault exposes the immutable installed record only.
        if fault is not None:
            raise fault from None
        return publication

    def peek(self):
        self._enter()
        try:
            return self._snapshot.queue[0] if self._snapshot.queue else None
        finally:
            self._busy = False

    def ack(self, token, /):
        self._enter()
        try:
            _record(token, PublicationToken, ("binding", "generation", "sequence", "frame"), "TYPE_TOKEN")
            _binding_domain(token.binding)
            _integer(token.generation, 0, _MAX, "TOKEN_GENERATION")
            _integer(token.sequence, 0, _MAX, "TOKEN_SEQUENCE")
            _frame_domain(token.frame)
            old = self._snapshot
            if not old.queue:
                return AckDisposition("REJECTED", "QUEUE_EMPTY")
            if token != old.queue[0].token:
                return AckDisposition("REJECTED", "NOT_OLDEST_TOKEN")
            prepared = replace(old, queue=old.queue[1:])
            result = AckDisposition("RELEASED", "OLDEST_RELEASED")
            self._snapshot = prepared
            return result
        finally:
            self._busy = False

    def reset_epoch(self, new_epoch, reason, /):
        self._enter()
        try:
            _text(new_epoch, "RESET_EPOCH")
            _text(reason, "RESET_REASON")
            old = self._snapshot
            if old.queue:
                return ResetDisposition("REJECTED", old.generation, "QUEUE_NOT_EMPTY")
            generation = self._add(old.generation, 1)
            prepared = replace(old, state=P4State(invalid_reason=reason), epoch=new_epoch,
                               generation=generation, last_frame_id=None, last_pts_ns=None)
            result = ResetDisposition("RESET", generation, reason)
            self._snapshot = prepared
            return result
        finally:
            self._busy = False

    def status(self):
        self._enter(allow_poisoned=True)
        try:
            old = self._snapshot
            valid = not self._poisoned and old.state is not None and old.state.valid is True
            return ConsumerStatus(old.epoch, old.generation, old.next_sequence,
                                  old.last_frame_id, old.last_pts_ns, len(old.queue),
                                  old.attempts, old.forwards, old.returned_only,
                                  old.missing_frames, valid, self._poisoned)
        finally:
            self._busy = False
