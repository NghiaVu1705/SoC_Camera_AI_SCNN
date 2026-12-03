"""M1CD1 full-head FP32 development decoder; no model, media or I/O.

Contract: docs/data_models.md[253214:267000], SHA256
be8be389c1018b3f36edb4ba66dffa49c65f0de36fcc06dc376d86ca4994a386.
Payloads and identities are declarations. Results never grant production,
calibration, association, native-origin, quality or further runtime authority.
"""
from __future__ import annotations

from dataclasses import dataclass
from fractions import Fraction
import hashlib
import json
import math
import struct

GRAPH_SHA256 = "b3113a956dcb88a5441b7122f4b63429345c5fd14f6d8f50adb12a4cafedcda7"
MODEL_SHA256 = "154300a98dedc3ad8f56810d75584267816253d0a9eecc5ccbececb4932fadde"
PREPROCESSING_ID = "COARSE_M1G1_M1P1_FP32_LAYOUT_1"
ALGORITHM = "COARSE_EDGE_FEATURE_CELLS_FP32_NMS_1"
PROFILE_SCHEMA = "EITS_NEXT_COARSE_FP32_DECODE_PROFILE_1"


@dataclass(frozen=True, slots=True)
class Rational:
    numerator: int
    denominator: int


@dataclass(frozen=True, slots=True)
class DeclaredContext:
    epoch: str
    frame_id: int
    pts_ns: int
    expected_frame_step: int
    max_gap_ns: int | None
    reset_reason: str | None


@dataclass(frozen=True, slots=True)
class ModelIdentity:
    graph_sha256: str
    model_source_sha256: str
    parameters_sha256: str


@dataclass(frozen=True, slots=True)
class FrameIdentity:
    opaque_id: str
    encoded_frame_sha256: str
    input_fp32_sha256: str
    preprocessing_id: str
    context: DeclaredContext


@dataclass(frozen=True, slots=True)
class FrameTransform:
    opaque_id: str
    frame_sha256: str
    raw_width: int
    raw_height: int
    resized_width: int
    resized_height: int
    pad_left: int
    pad_top: int
    pad_right: int
    pad_bottom: int
    scale_x: Rational
    scale_y: Rational


@dataclass(frozen=True, slots=True)
class DecodeContext:
    model: ModelIdentity
    frame: FrameIdentity
    transform: FrameTransform


@dataclass(frozen=True, slots=True)
class HeadPacket:
    head_id: str
    shape_chw: tuple[int, int, int]
    encoding: str
    model: ModelIdentity
    frame: FrameIdentity
    transform_sha256: str
    payload_sha256: str
    payload: bytes


@dataclass(frozen=True, slots=True)
class DecodeProfile:
    schema: str
    algorithm: str
    vehicle_logit_threshold: float
    motorcycle_logit_threshold: float
    rider_logit_threshold: float
    head_logit_threshold: float
    nms_iou: Rational
    max_selected: int


@dataclass(frozen=True, slots=True)
class AnchorRef:
    family: str
    row: int
    col: int


@dataclass(frozen=True, slots=True)
class ProposalRecord:
    ref: AnchorRef
    score_logit: float
    raw_channel_bits: tuple[int, ...]
    model_box: tuple[Rational, Rational, Rational, Rational] | None
    source_box: tuple[Rational, Rational, Rational, Rational] | None
    geometry_status: str
    geometry_reasons: tuple[str, ...]
    nms_status: str
    suppressed_by: AnchorRef | None
    subtype: str
    subtype_logit: float | None
    association_status: str
    parent_ref: AnchorRef | None
    ground_contact: None
    head_visibility: None


@dataclass(frozen=True, slots=True)
class FamilyCounts:
    family: str
    grid_cells: int
    selected: int
    geometry_rejected: int | None
    nms_input: int | None
    kept: int | None
    suppressed: int | None


@dataclass(frozen=True, slots=True)
class DecodeScope:
    algorithm: str
    fp32_decoding: bool
    declared_bindings_only: bool
    native_origin_verified: bool
    calibrated_confidence: bool
    association_verified: bool
    production_admission: bool
    quality_qualified: bool
    runtime_authorized: bool


@dataclass(frozen=True, slots=True)
class DecodedFrame:
    schema: str
    authority: str
    status: str
    context: DecodeContext
    profile: DecodeProfile
    payload_sha256: tuple[str, str]
    ledger: tuple[ProposalRecord, ...]
    candidates: tuple[ProposalRecord, ...]
    counts: tuple[FamilyCounts, ...]
    scope: DecodeScope


@dataclass(frozen=True, slots=True)
class DecodeHold:
    schema: str
    status: str
    stage: str
    code: str
    location: str | None
    context: DecodeContext | None
    profile: DecodeProfile | None
    counts: tuple[FamilyCounts, ...] | None
    payload_sha256: tuple[str, str] | None


@dataclass(slots=True)
class _ProposalData:
    """Private bounded NMS metadata; never escapes into a public result."""
    ref: AnchorRef
    score_logit: float
    raw_channel_bits: tuple[int, ...]
    model_box: tuple[Rational, Rational, Rational, Rational] | None
    source_box: tuple[Rational, Rational, Rational, Rational] | None
    geometry_status: str
    geometry_reasons: tuple[str, ...]
    nms_status: str
    suppressed_by: AnchorRef | None
    subtype: str
    subtype_logit: float | None


_MISSING = object()
_MAX_TIME = (1 << 63) - 1
_LAYOUTS = (("vehicle", 8, 48, 80, 0, 2, 3, 4, 5),
            ("rider", 4, 96, 160, 0, 1, 2, 3, 4),
            ("head", 4, 96, 160, 5, 6, 7, 8, 9))


def _int(value, lo, hi):
    return type(value) is int and lo <= value <= hi


def _text(value):
    if type(value) is not str or not value or len(value) > 128 or "\0" in value:
        return False
    try:
        return len(value.encode("utf-8")) <= 128
    except UnicodeEncodeError:
        return False


def _sha(value):
    return (type(value) is str and len(value) == 64
            and all(c in "0123456789abcdef" for c in value))


def _fields(obj, validators, prefix):
    for name, check in validators:
        if not check(getattr(obj, name, _MISSING)):
            return prefix + "." + name
    return None


def _rational(value, prefix, upper=None):
    if type(value) is not Rational:
        return prefix
    if type(getattr(value, "numerator", _MISSING)) is not int:
        return prefix + ".numerator"
    if upper is not None and not 0 <= value.numerator <= upper:
        return prefix + ".numerator"
    if type(getattr(value, "denominator", _MISSING)) is not int or value.denominator <= 0:
        return prefix + ".denominator"
    if upper is not None and value.denominator > upper:
        return prefix + ".denominator"
    # Bound input integers before gcd, preserving numerator/denominator order.
    if math.gcd(value.numerator, value.denominator) != 1:
        return prefix
    return None


def _model(value, prefix):
    if type(value) is not ModelIdentity:
        return prefix
    return _fields(value, (("graph_sha256", _sha), ("model_source_sha256", _sha),
                           ("parameters_sha256", _sha)), prefix)


def _context(value, prefix):
    if type(value) is not DeclaredContext:
        return prefix
    return _fields(value, (("epoch", _text),
                           ("frame_id", lambda x: _int(x, 0, _MAX_TIME)),
                           ("pts_ns", lambda x: _int(x, 0, _MAX_TIME)),
                           ("expected_frame_step", lambda x: _int(x, 1, _MAX_TIME)),
                           ("max_gap_ns", lambda x: x is None or _int(x, 1, _MAX_TIME)),
                           ("reset_reason", lambda x: x is None or _text(x))), prefix)


def _frame(value, prefix):
    if type(value) is not FrameIdentity:
        return prefix
    bad = _fields(value, (("opaque_id", _text), ("encoded_frame_sha256", _sha),
                           ("input_fp32_sha256", _sha),
                           ("preprocessing_id", lambda x: type(x) is str)), prefix)
    return bad or _context(getattr(value, "context", _MISSING), prefix + ".context")


def _transform(value, prefix):
    if type(value) is not FrameTransform:
        return prefix
    checks = (("opaque_id", _text), ("frame_sha256", _sha),
              ("raw_width", lambda x: _int(x, 1, 8192)),
              ("raw_height", lambda x: _int(x, 1, 8192)))
    bad = _fields(value, checks, prefix)
    if bad:
        return bad
    if value.raw_width * value.raw_height > 67108864:
        return prefix + ".raw_height"
    for name in ("resized_width", "resized_height", "pad_left", "pad_top", "pad_right", "pad_bottom"):
        if not _int(getattr(value, name, _MISSING), 0, 8192):
            return prefix + "." + name
    for name in ("scale_x", "scale_y"):
        bad = _rational(getattr(value, name, _MISSING), prefix + "." + name, 8192)
        if bad:
            return bad
    return None


def _expected(value):
    bad = _model(getattr(value, "model", _MISSING), "expected.model")
    if not bad:
        bad = _frame(getattr(value, "frame", _MISSING), "expected.frame")
    return bad or _transform(getattr(value, "transform", _MISSING), "expected.transform")


def _profile(value):
    bad = _fields(value, (("schema", lambda x: type(x) is str and x == PROFILE_SCHEMA),
                           ("algorithm", lambda x: type(x) is str and x == ALGORITHM)), "profile")
    if bad:
        return bad
    for name in ("vehicle_logit_threshold", "motorcycle_logit_threshold",
                 "rider_logit_threshold", "head_logit_threshold"):
        v = getattr(value, name, _MISSING)
        if type(v) is not float or not math.isfinite(v):
            return "profile." + name
    bad = _rational(getattr(value, "nms_iou", _MISSING), "profile.nms_iou", 1000000)
    if bad:
        return bad
    if value.nms_iou.numerator > value.nms_iou.denominator:
        return "profile.nms_iou"
    if not _int(getattr(value, "max_selected", _MISSING), 1, 1024):
        return "profile.max_selected"
    return None


def _packet(value, prefix):
    if type(getattr(value, "head_id", _MISSING)) is not str:
        return prefix + ".head_id"
    shape = getattr(value, "shape_chw", _MISSING)
    if type(shape) is not tuple:
        return prefix + ".shape_chw"
    # A non-three-dimensional tuple is a wrong shape; never traverse an
    # arbitrarily long caller tuple. Exact member types of CHW are checked here.
    if len(shape) == 3 and any(type(x) is not int for x in shape):
        return prefix + ".shape_chw"
    if type(getattr(value, "encoding", _MISSING)) is not str:
        return prefix + ".encoding"
    bad = _model(getattr(value, "model", _MISSING), prefix + ".model")
    if not bad:
        bad = _frame(getattr(value, "frame", _MISSING), prefix + ".frame")
    if bad:
        return bad
    return _fields(value, (("transform_sha256", _sha), ("payload_sha256", _sha),
                           ("payload", lambda x: type(x) is bytes)), prefix)


def _half_up(n, d):
    q, r = divmod(n, d)
    return q + (2 * r >= d)


def _transform_valid(t):
    if 640 * t.raw_height <= 384 * t.raw_width:
        rw, rh = 640, _half_up(640 * t.raw_height, t.raw_width)
    else:
        rw, rh = _half_up(384 * t.raw_width, t.raw_height), 384
    if not rw or not rh:
        return False
    left, top = (640 - rw) // 2, (384 - rh) // 2
    return ((t.resized_width, t.resized_height, t.pad_left, t.pad_top,
             t.pad_right, t.pad_bottom) == (rw, rh, left, top, 640 - rw - left, 384 - rh - top)
            and (t.scale_x.numerator, t.scale_x.denominator) == _pair(Fraction(rw, t.raw_width))
            and (t.scale_y.numerator, t.scale_y.denominator) == _pair(Fraction(rh, t.raw_height)))


def _transform_sha(t):
    wire = {name: getattr(t, name) for name in
            ("opaque_id", "frame_sha256", "raw_width", "raw_height", "resized_width",
             "resized_height", "pad_left", "pad_top", "pad_right", "pad_bottom")}
    for name in ("scale_x", "scale_y"):
        v = getattr(t, name)
        wire[name] = {"numerator": v.numerator, "denominator": v.denominator}
    raw = json.dumps(wire, ensure_ascii=False, sort_keys=True,
                     separators=(",", ":"), allow_nan=False).encode("utf-8")
    return hashlib.sha256(raw).hexdigest()


def _pair(value):
    return value.numerator, value.denominator


def _rat(value):
    return Rational(value.numerator, value.denominator)


def _fraction(value):
    return Fraction(value.numerator, value.denominator)


def _scalar(payload, channel, index, cells):
    return struct.unpack_from("<f", payload, 4 * (channel * cells + index))[0]


def _from_bits(bits):
    return struct.unpack("<f", struct.pack("<I", bits))[0]


def _geometry(bits, layout, row, col, t):
    _, stride, _, _, _, wc, hc, xc, yc = layout
    w, h, dx, dy = (Fraction(*_from_bits(bits[c]).as_integer_ratio()) for c in (wc, hc, xc, yc))
    reasons = []
    for invalid, reason in ((w <= 0, "WIDTH_NONPOSITIVE"), (h <= 0, "HEIGHT_NONPOSITIVE"),
                            (not 0 <= dx < 1, "DX_OUT_OF_CELL"),
                            (not 0 <= dy < 1, "DY_OUT_OF_CELL")):
        if invalid:
            reasons.append(reason)
    if reasons:
        return None, None, tuple(reasons)
    cx, cy = stride * (col + dx), stride * (row + dy)
    box = (cx - stride * w / 2, cy - stride * h / 2,
           cx + stride * w / 2, cy + stride * h / 2)
    left, top = t.pad_left, t.pad_top
    right, bottom = left + t.resized_width, top + t.resized_height
    if not (left <= cx < right and top <= cy < bottom):
        reasons.append("CENTER_OUTSIDE_CONTENT")
    if not (left <= box[0] and top <= box[1] and box[2] <= right and box[3] <= bottom):
        reasons.append("BOX_OUTSIDE_CONTENT")
    model_box = tuple(_rat(v) for v in box)
    if reasons:
        return model_box, None, tuple(reasons)
    source = ((box[0] - left) * t.raw_width / t.resized_width,
              (box[1] - top) * t.raw_height / t.resized_height,
              (box[2] - left) * t.raw_width / t.resized_width,
              (box[3] - top) * t.raw_height / t.resized_height)
    return model_box, tuple(_rat(v) for v in source), ()


def _overlap(left, right, threshold):
    a = tuple(_fraction(v) for v in left)
    b = tuple(_fraction(v) for v in right)
    iw, ih = max(0, min(a[2], b[2]) - max(a[0], b[0])), max(0, min(a[3], b[3]) - max(a[1], b[1]))
    intersection = iw * ih
    union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - intersection
    return intersection > _fraction(threshold) * union


def _hold(stage, code, location=None, context=None, profile=None, counts=None, hashes=None):
    return DecodeHold("EITS_NEXT_COARSE_FP32_DECODE_HOLD_1", "HOLD", stage, code,
                      location, context, profile, counts, hashes)


def decode_coarse_fp32_candidates(vehicle_packet, rider_packet, expected, profile, /,
                                 *, development_model_identity=None):
    """Decode one complete declared frame; never infer source truth or labels.

    Every finite selected invalid geometry is retained as rejected. Whole HOLD
    applies only to declared transport, binding, nonfinite or selection-capacity
    failures. All emitted records own immutable metadata, not borrowed tensors.
    An explicit development identity selects a newly recorded FP32 source tuple;
    it grants no historical receipt or integer-model compatibility. The graph,
    tensor layouts, payload hashes and frame bindings remain checked normally.
    """
    for value, cls, name in ((vehicle_packet, HeadPacket, "vehicle_packet"),
                              (rider_packet, HeadPacket, "rider_packet"),
                              (expected, DecodeContext, "expected"),
                              (profile, DecodeProfile, "profile")):
        if type(value) is not cls:
            return _hold("INPUT", "TYPE", name)
    bad = (_expected(expected) or _profile(profile) or _packet(vehicle_packet, "vehicle_packet")
           or _packet(rider_packet, "rider_packet"))
    if bad:
        return _hold("INPUT", "FIELD", bad)
    packets = (vehicle_packet, rider_packet)
    for packet, name, shape, length in ((vehicle_packet, "vehicle_packet", (8, 48, 80), 122880),
                                      (rider_packet, "rider_packet", (13, 96, 160), 798720)):
        if packet.head_id != name.replace("_packet", "_head") or len(packet.shape_chw) != 3 or packet.shape_chw != shape or packet.encoding != "FP32_LE_CHW":
            return _hold("INPUT", "SHAPE", name)
        if len(packet.payload) != length:
            return _hold("INPUT", "LENGTH", name + ".payload")
    if development_model_identity is None:
        admitted_model = (expected.model.graph_sha256 == GRAPH_SHA256
                          and expected.model.model_source_sha256 == MODEL_SHA256)
    else:
        if (_model(development_model_identity, "development_model_identity")
                or development_model_identity.graph_sha256 != GRAPH_SHA256):
            return _hold("INPUT", "FIELD", "development_model_identity")
        admitted_model = expected.model == development_model_identity
    if not admitted_model:
        return _hold("BINDING", "MODEL", "expected.model")
    if expected.frame.preprocessing_id != PREPROCESSING_ID:
        return _hold("BINDING", "FRAME", "expected.frame.preprocessing_id")
    t = expected.transform
    if t.opaque_id != expected.frame.opaque_id or t.frame_sha256 != expected.frame.encoded_frame_sha256:
        return _hold("BINDING", "TRANSFORM", "expected.transform.frame")
    if not _transform_valid(t):
        return _hold("BINDING", "TRANSFORM", "expected.transform")
    transform_sha = _transform_sha(t)
    for packet, name in ((vehicle_packet, "vehicle_packet"), (rider_packet, "rider_packet")):
        # All compared records were admitted as exact native immutable types.
        if packet.model != expected.model:
            return _hold("BINDING", "MODEL", name + ".model")
        if packet.frame != expected.frame:
            return _hold("BINDING", "FRAME", name + ".frame")
        if packet.transform_sha256 != transform_sha:
            return _hold("BINDING", "TRANSFORM", name + ".transform_sha256")
        if hashlib.sha256(packet.payload).hexdigest() != packet.payload_sha256:
            return _hold("BINDING", "PAYLOAD", name + ".payload_sha256")
    hashes = (vehicle_packet.payload_sha256, rider_packet.payload_sha256)
    for packet in packets:
        for i, (bits,) in enumerate(struct.iter_unpack("<I", packet.payload)):
            if bits & 0x7f800000 == 0x7f800000:
                return _hold("FLOAT", "NONFINITE", packet.head_id + "/" + str(i), expected, profile, hashes=hashes)
    thresholds = (profile.vehicle_logit_threshold, profile.rider_logit_threshold, profile.head_logit_threshold)
    selected = []
    for layout, threshold in zip(_LAYOUTS, thresholds):
        family, _, height, width, score_channel, *_ = layout
        packet = vehicle_packet if family == "vehicle" else rider_packet
        cells = height * width
        selected.append(sum(_scalar(packet.payload, score_channel, i, cells) >= threshold for i in range(cells)))
    if sum(selected) > profile.max_selected:
        counts = tuple(FamilyCounts(layout[0], layout[2] * layout[3], number, None, None, None, None)
                       for layout, number in zip(_LAYOUTS, selected))
        return _hold("CAPACITY", "SELECTED_CAP", "selected", expected, profile, counts, hashes)
    # The full count above reserves at most1024 records/raw-channel tuples and
    # O(selected) ledger/priority/kept references. No per-unselected-cell record.
    pending = []
    for layout, threshold in zip(_LAYOUTS, thresholds):
        family, _, height, width, score_channel, *_ = layout
        packet = vehicle_packet if family == "vehicle" else rider_packet
        cells = height * width
        channels = packet.shape_chw[0]
        for index in range(cells):
            score = _scalar(packet.payload, score_channel, index, cells)
            if score < threshold:
                continue
            row, col = divmod(index, width)
            bits = tuple(struct.unpack_from("<I", packet.payload, 4 * (c * cells + index))[0] for c in range(channels))
            model_box, source_box, reasons = _geometry(bits, layout, row, col, t)
            subtype_logit = _from_bits(bits[1]) if family == "vehicle" else None
            subtype = ("MOTORCYCLE_CANDIDATE" if subtype_logit >= profile.motorcycle_logit_threshold
                       else "UNKNOWN") if family == "vehicle" else "NOT_APPLICABLE"
            pending.append(_ProposalData(AnchorRef(family, row, col), score, bits, model_box, source_box,
                                         "GEOMETRY_REJECTED" if reasons else "VALID", reasons,
                                         "NOT_ELIGIBLE" if reasons else "KEPT", None, subtype, subtype_logit))
    if len(pending) != sum(selected):
        raise RuntimeError("Internal selection conservation failure")
    candidate_indices, counts = [], []
    for layout, number in zip(_LAYOUTS, selected):
        family, _, height, width, *_ = layout
        priority = sorted((i for i, record in enumerate(pending)
                           if record.ref.family == family and record.geometry_status == "VALID"),
                          key=lambda i: (-pending[i].score_logit, pending[i].ref.row, pending[i].ref.col))
        kept, suppressed = [], 0
        for i in priority:
            record = pending[i]
            suppressor = next((k for k in kept if _overlap(record.model_box, k.model_box, profile.nms_iou)), None)
            if suppressor is None:
                kept.append(record)
                candidate_indices.append(i)
            else:
                record.nms_status = "SUPPRESSED"
                record.suppressed_by = suppressor.ref
                suppressed += 1
        rejected = number - len(priority)
        if number != rejected + len(priority) or len(priority) != len(kept) + suppressed:
            raise RuntimeError("Internal NMS conservation failure")
        counts.append(FamilyCounts(family, height * width, number, rejected, len(priority), len(kept), suppressed))
    # Construct each public record once, after all NMS decisions. Even at cap,
    # there is no replacement/transient 1025th public ProposalRecord.
    ledger = tuple(ProposalRecord(p.ref, p.score_logit, p.raw_channel_bits, p.model_box, p.source_box,
                                  p.geometry_status, p.geometry_reasons, p.nms_status, p.suppressed_by,
                                  p.subtype, p.subtype_logit, "UNKNOWN", None, None, None) for p in pending)
    candidates = tuple(ledger[i] for i in candidate_indices)
    total_input = sum(c.nms_input for c in counts)
    status = "EMPTY" if not sum(selected) else "ALL_GEOMETRY_REJECTED" if not total_input else "CANDIDATES"
    scope = DecodeScope(ALGORITHM, True, True, False, False, False, False, False, False)
    return DecodedFrame("EITS_NEXT_COARSE_FP32_DECODE_FRAME_1", "DECLARED_FP32_CANDIDATES_ONLY", status,
                        expected, profile, hashes, ledger, candidates, tuple(counts), scope)
