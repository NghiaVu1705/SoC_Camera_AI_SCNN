"""M4A bridge pure metadata: sparse targets từ explicit invented records.

Không import Torch/NumPy, đọc files/media hoặc viết labels. Claim flags không
là admission; mọi kết quả hiện chỉ SYNTHETIC_ONLY. Tensorization nằm ở runner
numeric có root release riêng, không ở API metadata này.
"""
from __future__ import annotations

import copy
from fractions import Fraction
import hashlib
import json
import math

SCHEMA = "EITS_M4_TASK_ENVELOPE_2"
GRAPH_SHA = "b3113a956dcb88a5441b7122f4b63429345c5fd14f6d8f50adb12a4cafedcda7"
CTC_ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVXYZ"
PROTECTED = ("human_reviewed", "independent_gold", "training_authorized")
TOP_KEYS = {"schema", "scope", "task", "target_family", "identity", "pins", "native_wh", "profile", "rights", "claims", "objects", "coverage", "roi", "time"}
IDENTITY_KEYS = {"source_id", "record_id", "group_id", "split", "frame_id", "epoch_id"}
PROFILE_KEYS = {"id", "sha256", "target_hw", "interpolation", "pad", "normalization"}
OBJECT_KEYS = {"id", "kind", "identity", "source_unit", "bbox", "visibility", "parent_id", "association", "subtype", "class_name", "observations", "corners", "corner_status", "literal", "row_order", "row_index", "readability", "target_text"}
PIN_KEYS = {"graph_sha256", "profile_sha256", "schema_sha256", "source_sha256", "original_record_sha256"}
KINDS = {"vehicle", "rider", "head", "plate", "flat_detection", "ocr_row"}
PARENTS = {"rider": "vehicle", "head": "rider", "plate": "vehicle", "ocr_row": "plate"}
FLAT_CLASSES = ("motorcycle", "car", "truck", "person")
TASKS = {"flat4", "coarse", "helmet", "plate", "ocr"}
SCHEMA_DESCRIPTOR = {
    "schema": SCHEMA, "top_keys": sorted(TOP_KEYS), "identity_keys": sorted(IDENTITY_KEYS),
    "profile_keys": sorted(PROFILE_KEYS), "object_keys": sorted(OBJECT_KEYS),
    "pin_keys": sorted(PIN_KEYS), "tasks": sorted(TASKS), "kinds": sorted(KINDS),
    "bounds": {"objects": 64, "ignore_boxes": 64, "native_dimension": 8192,
               "literal_utf8_bytes": 40, "json_nodes": 8192, "json_depth": 12,
               "integer_abs_bits": 64, "dict_key_utf8_bytes": 128, "strict_utf8": True},
    "scope": "SYNTHETIC_ONLY", "missing_masks": False,
    "CTC_alphabet": CTC_ALPHABET, "CTC_blank": 35, "CTC_T": 40,
    "synthetic_review_namespace": "SYNTHETIC_REVIEW_V2",
    "review_binding": "sha256(all_envelope_except_claims_review_original_pin_plus_exact_affine_v2)",
}


class BridgeHold(ValueError):
    def __init__(self, code):
        self.code = code
        super().__init__(code)


def canonical_sha(value):
    _json_guard(value)
    raw = json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"), allow_nan=False).encode()
    return hashlib.sha256(raw).hexdigest()


def record_fingerprint(envelope):
    """Fingerprint original content, excluding binding pins tự tham chiếu."""
    _json_guard(envelope)
    _need(type(envelope) is dict, 'RECORD_FINGERPRINT_FIELDS')
    return canonical_sha({k: v for k, v in envelope.items() if k != "pins"})


def review_fingerprint(envelope):
    """V2 binds all supervision content plus exact transform, no claim authority."""
    _json_guard(envelope)
    try:
        _need(type(envelope) is dict and set(envelope) == TOP_KEYS, 'REVIEW_ENVELOPE_FIELDS')
        _need(type(envelope['pins']) is dict and type(envelope['coverage']) is dict and type(envelope['profile']) is dict, 'REVIEW_BINDING_FIELDS')
        payload = copy.deepcopy({k:v for k,v in envelope.items() if k != 'claims'})
        payload['pins'].pop('original_record_sha256',None)
        payload['coverage'].pop('review',None)
        roi = envelope['roi']
        affine = affine_plan(envelope['native_wh'],envelope['profile']['target_hw'],roi['bbox'] if roi is not None else None,
                             'ties_even' if envelope['task'] == 'flat4' else 'half_up')
        serialized = {k: ([int(v) for v in value] if k == 'roi' else [value.numerator,value.denominator] if isinstance(value,Fraction) else list(value) if type(value) is tuple else value) for k,value in affine.items()}
        return canonical_sha({'review_algorithm':'EITS_M4_FULL_SUPERVISION_REVIEW_2','envelope':payload,
                              'transform':{'affine':serialized,'edge_coordinates':True,'center_odd_extra':'bottom_right',
                                           'footprints':'whole_cell_inside_content_strict_disjoint_ignore_objects',
                                           'rounding':'ties_even' if envelope['task'] == 'flat4' else 'half_up'}})
    except BridgeHold:
        raise
    except (TypeError,KeyError,ValueError,AttributeError,IndexError,OverflowError):
        raise BridgeHold('REVIEW_BINDING_FIELDS') from None


def _json_guard(value):
    count = [0]
    def visit(item, depth):
        count[0] += 1
        _need(depth <= 12 and count[0] <= 8192, "JSON_BOUND")
        if type(item) is dict:
            _need(len(item) <= 64, "JSON_OBJECT_BOUND")
            for key in item:
                _need(type(key) is str, 'JSON_KEY_TYPE')
                _need(len(key) <= 128 and '\x00' not in key, 'JSON_KEY_BOUND')
                try: raw_key = key.encode('utf-8',errors='strict')
                except UnicodeError: raise BridgeHold('JSON_UTF8_KEY') from None
                _need(len(raw_key) <= 128 and '\x00' not in key, 'JSON_KEY_BOUND')
            for child in item.values(): visit(child, depth+1)
        elif type(item) is list:
            _need(len(item) <= 64, "JSON_ARRAY_BOUND")
            for child in item: visit(child, depth+1)
        elif type(item) is str:
            _need(len(item) <= 256 and '\x00' not in item, 'JSON_STRING_BOUND')
            try: raw_value = item.encode('utf-8',errors='strict')
            except UnicodeError: raise BridgeHold('JSON_UTF8_VALUE') from None
            _need(len(raw_value) <= 256 and '\x00' not in item, "JSON_STRING_BOUND")
        elif type(item) is int:
            _need(item.bit_length() <= 64, 'JSON_INTEGER_BITS')
        else:
            _need(item is None or type(item) is bool or type(item) is float and math.isfinite(item), "JSON_VALUE")
    visit(value, 0)


def _need(ok, code):
    if not ok:
        raise BridgeHold(code)


def _sha(value):
    return type(value) is str and len(value) == 64 and all(c in "0123456789abcdef" for c in value)


def _text(value):
    if type(value) is not str or len(value) > 128 or '\x00' in value: return False
    try: return 0 < len(value.encode('utf-8',errors='strict')) <= 128
    except UnicodeError: return False


SCHEMA_SHA = canonical_sha(SCHEMA_DESCRIPTOR)


def _box(value, wh):
    _need(type(value) is list and len(value) == 4 and all(type(v) is int for v in value), "BBOX_TYPE")
    _need(0 <= value[0] < value[2] <= wh[0] and 0 <= value[1] < value[3] <= wh[1], "BBOX_BOUNDS")
    return tuple(Fraction(v) for v in value)


def affine_plan(native_wh, target_hw, roi=None, rounding="half_up"):
    """Exact rational native-edge transform; metadata only, no pixel renderer."""
    _need(type(native_wh) in (list, tuple) and len(native_wh) == 2 and all(type(v) is int and 1 <= v <= 8192 for v in native_wh), "NATIVE_DIMENSIONS")
    _need(type(target_hw) in (list, tuple) and len(target_hw) == 2 and all(type(v) is int and 1 <= v <= 640 for v in target_hw), "TARGET_DIMENSIONS")
    _need(rounding in ("half_up", "ties_even"), "ROUNDING_PROFILE")
    w, h = native_wh
    if roi is not None: _box(roi, native_wh)
    box = (0, 0, w, h) if roi is None else roi
    cw, ch = box[2]-box[0], box[3]-box[1]
    th, tw = target_hw
    scale = min(Fraction(tw, cw), Fraction(th, ch))
    def rounded(value):
        if rounding == "half_up":
            return (2*value.numerator+value.denominator)//(2*value.denominator)
        _need(rounding == "ties_even", "ROUNDING_PROFILE")
        q, r = divmod(value.numerator, value.denominator)
        return q + int(2*r > value.denominator or (2*r == value.denominator and q % 2))
    rw, rh = max(1, rounded(cw*scale)), max(1, rounded(ch*scale))
    left, top = (tw-rw)//2, (th-rh)//2
    return {"roi": tuple(Fraction(v) for v in box), "sx": Fraction(rw, cw), "sy": Fraction(rh, ch),
            "left": left, "top": top, "rw": rw, "rh": rh, "target_hw": (th, tw)}


def _point(x, y, affine):
    return (x-affine["roi"][0])*affine["sx"]+affine["left"], (y-affine["roi"][1])*affine["sy"]+affine["top"]


def _identity(value):
    _need(type(value) is dict and set(value) == IDENTITY_KEYS, "IDENTITY_FIELDS")
    _need(all(_text(value[k]) for k in ("source_id", "record_id", "group_id", "epoch_id")), "IDENTITY_FORMAT")
    _need(value["split"] in ("train", "dev", "test") and type(value["frame_id"]) is int and 0 <= value["frame_id"] < 2**63, "IDENTITY_FRAME_SPLIT")


def _validate(envelope):
    _need(type(envelope) is dict and set(envelope) == TOP_KEYS, "ENVELOPE_CLOSED_FIELDS")
    _need(envelope["schema"] == SCHEMA and envelope["scope"] == "SYNTHETIC_ONLY", "SCOPE_NOT_INVENTED")
    _need(envelope["task"] in TASKS and envelope["target_family"] in ("scnn_frozen", "tiny_flat4"), "TASK_FAMILY")
    _identity(envelope["identity"])
    wh = envelope["native_wh"]
    _need(type(wh) is list and len(wh) == 2 and all(type(v) is int and 1 <= v <= 8192 for v in wh), "NATIVE_DIMENSIONS")
    p = envelope["profile"]
    _need(type(p) is dict and set(p) == PROFILE_KEYS and _text(p["id"]) and _sha(p["sha256"]), "PROFILE_FIELDS")
    expected = {"flat4": [384, 640], "coarse": [384, 640], "helmet": [96, 96], "plate": [128, 192], "ocr": [32, 160]}[envelope["task"]]
    _need(p["target_hw"] == expected, "PROFILE_SHAPE")
    if envelope["task"] == "flat4":
        _need(p["interpolation"] == "bilinear" and p["pad"] == 114 and p["normalization"] == "u8/255", "FLAT4_PROFILE_SEPARATION")
    else:
        _need(p["interpolation"] in ("nearest_p0", "bilinear_dsv") and p["pad"] == 128 and p["normalization"] == "(u8-128)/128", "SCNN_PROFILE_SEPARATION")
    pins = envelope["pins"]
    _need(type(pins) is dict and set(pins) == PIN_KEYS and all(_sha(v) for v in pins.values()), "OPAQUE_PIN_FIELDS")
    _need(pins["profile_sha256"] == p["sha256"] and pins["original_record_sha256"] == record_fingerprint(envelope), "RECORD_PROFILE_PIN_MISMATCH")
    _need(pins["schema_sha256"] == SCHEMA_SHA, "SCHEMA_PIN_MISMATCH")
    _need(p["sha256"] == canonical_sha({k: v for k, v in p.items() if k != "sha256"}), "PROFILE_CONTENT_PIN")
    if envelope["target_family"] == "scnn_frozen":
        _need(pins["graph_sha256"] == GRAPH_SHA, "FROZEN_GRAPH_PIN")
    rights = envelope["rights"]
    _need(type(rights) is dict and set(rights) == {"namespace", "ref_sha256", "intended_use"}
          and rights["namespace"] == "INVENTED_FIXTURE_NOT_PUBLISHER" and _sha(rights["ref_sha256"])
          and rights["intended_use"] == "synthetic_preflight", "RIGHTS_SCOPE_NOT_SYNTHETIC")
    _need(type(envelope["claims"]) is dict and set(envelope["claims"]).issubset(PROTECTED), "CLAIM_FIELDS")
    _need(all(type(v) is bool for v in envelope["claims"].values()), "CLAIM_TYPE")
    objects = envelope["objects"]
    _need(type(objects) is list and len(objects) <= 64, "OBJECT_BOUND")
    by_id = {}
    for obj in objects:
        _need(type(obj) is dict and set(obj).issubset(OBJECT_KEYS) and {"id", "kind", "identity", "source_unit"}.issubset(obj), "OBJECT_CLOSED_FIELDS")
        _need(_text(obj["id"]) and obj["id"] not in by_id and obj["kind"] in KINDS, "OBJECT_ID_KIND")
        _identity(obj["identity"])
        _need(obj["identity"] == envelope["identity"], "OBJECT_SOURCE_FRAME_EPOCH_GROUP_MISMATCH")
        unit = {"flat_detection": "flat_detection", "ocr_row": "observed_ocr_row"}.get(obj["kind"], "individual_"+obj["kind"])
        _need(obj["source_unit"] == unit, "COMPOSITE_CANNOT_BECOME_ENTITY")
        if obj.get("bbox") is not None:
            _box(obj["bbox"], wh)
        _need(obj.get("visibility", "UNKNOWN") in ("VISIBLE", "PARTIALLY_VISIBLE", "OCCLUDED", "UNKNOWN"), "VISIBILITY_STATE")
        _need(obj.get("readability", "UNKNOWN") in ("READABLE", "UNREADABLE", "UNKNOWN"), "READABILITY_STATE")
        _need(obj.get("row_order", "UNKNOWN") in ("TOP_TO_BOTTOM", "UNKNOWN"), "ROW_ORDER_STATE")
        observations = obj.get("observations", {})
        _need(type(observations) is dict and set(observations).issubset({"ground_contact", "head_visibility"}), "OBSERVATION_FIELDS")
        for key, observation in observations.items():
            _need(type(observation) is dict, "OBSERVATION_TYPE")
            allowed = ("observed", "unobserved") if key == "ground_contact" else ("full_visible", "partial_visible", "unobserved")
            _need(observation.get("status") in allowed, "OBSERVATION_STATUS")
            fields = {"status"} if observation["status"] == "unobserved" else {"status", "record_sha256"} | ({"point"} if key == "ground_contact" else set())
            _need(set(observation) == fields, "OBSERVATION_CLOSED_FIELDS")
        _need(obj.get("parent_id") is None or _text(obj["parent_id"]), "PARENT_ID_TYPE")
        by_id[obj["id"]] = obj
    for obj in objects:
        parent = obj.get("parent_id")
        association = obj.get("association", "UNKNOWN")
        _need(association in ("CONFIRMED", "UNKNOWN"), "ASSOCIATION_STATE")
        if parent is not None:
            _need(parent in by_id and parent != obj["id"] and PARENTS.get(obj["kind"]) == by_id[parent]["kind"], "PARENT_KIND_OR_ORPHAN")
        _need(not (association == "CONFIRMED" and obj["kind"] in PARENTS and parent is None), "CONFIRMED_PARENT_MISSING")
    for obj in objects:
        parent = obj.get("parent_id")
        seen = {obj["id"]}
        while parent is not None:
            _need(parent not in seen, "PARENT_CYCLE")
            seen.add(parent); parent = by_id[parent].get("parent_id")
    cov = envelope["coverage"]
    _need(type(cov) is dict and set(cov) == {"status", "negative_authorization", "ignore_boxes", "review"}, "COVERAGE_FIELDS")
    _need(cov["status"] in ("complete", "partial", "unknown") and cov["negative_authorization"] in ("withheld", "reviewed_background"), "COVERAGE_VALUE")
    _need(type(cov["ignore_boxes"]) is list and len(cov["ignore_boxes"]) <= 64, "IGNORE_BOUND")
    for box in cov["ignore_boxes"]: _box(box, wh)
    if envelope["roi"] is not None:
        roi = envelope["roi"]
        _need(type(roi) is dict and set(roi) == {"entity_id", "bbox"} and _text(roi["entity_id"]) and roi["entity_id"] in by_id, "ROI_IDENTITY")
        _box(roi["bbox"], wh)
    time = envelope["time"]
    _need(type(time) is dict and set(time) == {"kind", "pts_ns", "rate_policy_sha256"}, "TIME_FIELDS")
    _need(time["kind"] in ("static_image", "synthetic_clock", "nominal_declared", "measured_pts")
          and (time["pts_ns"] is None or type(time["pts_ns"]) is int and 0 <= time["pts_ns"] < 2**63)
          and (time["rate_policy_sha256"] is None or _sha(time["rate_policy_sha256"])), "TIME_VALUE")
    return by_id


def _known_negative(envelope):
    c = envelope["coverage"]
    r = c["review"]
    return (c["status"] == "complete" and c["negative_authorization"] == "reviewed_background"
            and type(r) is dict and set(r) == {"namespace", "author", "reviewer", "record_sha256"}
            and r["namespace"] == "SYNTHETIC_REVIEW_V2" and _text(r["author"]) and _text(r["reviewer"])
            and r["author"] != r["reviewer"] and r["record_sha256"] == review_fingerprint(envelope))


def _background(envelope, affine, specifications):
    """Compress exact fully-covered native footprints into linear-index runs."""
    exclude = [_box(o["bbox"], envelope["native_wh"]) for o in envelope["objects"] if o.get("bbox") is not None]
    exclude += [_box(b, envelope["native_wh"]) for b in envelope["coverage"]["ignore_boxes"]]
    result = []
    for head, channel, stride in specifications:
        h, w = affine["target_hw"][0]//stride, affine["target_hw"][1]//stride
        runs, start, last, count = [], None, None, 0
        for y in range(h):
            for x in range(w):
                px, py = x*stride, y*stride
                if not (affine["left"] <= px and px+stride <= affine["left"]+affine["rw"] and affine["top"] <= py and py+stride <= affine["top"]+affine["rh"]):
                    continue
                b = (affine["roi"][0]+Fraction(px-affine["left"], 1)/affine["sx"],
                     affine["roi"][1]+Fraction(py-affine["top"], 1)/affine["sy"],
                     affine["roi"][0]+Fraction(px+stride-affine["left"], 1)/affine["sx"],
                     affine["roi"][1]+Fraction(py+stride-affine["top"], 1)/affine["sy"])
                if not all(b[2] < a[0] or b[0] > a[2] or b[3] < a[1] or b[1] > a[3] for a in exclude):
                    continue
                i = y*w+x; count += 1
                if start is None: start = last = i
                elif i == last+1: last = i
                else: runs.append([start, last-start+1]); start = last = i
        if start is not None: runs.append([start, last-start+1])
        result.append({"head": head, "channel": channel, "shape_hw": [h, w], "runs": runs, "count": count, "value": 0})
    return result


def _quad(points, box):
    _need(type(points) is list and len(points) == 4 and all(type(p) is list and len(p) == 2 and all(type(v) is int for v in p) for p in points), "QUAD_FIELDS")
    _need(len({tuple(p) for p in points}) == 4 and points[0] == min(points, key=lambda p: (p[1], p[0])), "QUAD_ORDER_DISTINCT")
    _need(all(box[0] <= p[0] <= box[2] and box[1] <= p[1] <= box[3] for p in points), "QUAD_BOUNDS")
    for i in range(4):
        a, b, c = points[i], points[(i+1)%4], points[(i+2)%4]
        _need((b[0]-a[0])*(c[1]-b[1])-(b[1]-a[1])*(c[0]-b[0]) > 0, "QUAD_CONVEX_CLOCKWISE")


def _reserve(box, affine, used):
    cx, cy = _point((box[0]+box[2])/2, (box[1]+box[3])/2, affine)
    width, height = (box[2]-box[0])*affine["sx"], (box[3]-box[1])*affine["sy"]
    preferred = 4 if max(width, height) <= 64 else 8
    options = {}
    for stride in (preferred, 12-preferred):
        h, w = affine["target_hw"][0]//stride, affine["target_hw"][1]//stride
        valid = [(y, x) for y in range(h) for x in range(w) if affine["left"] <= (x+Fraction(1,2))*stride < affine["left"]+affine["rw"] and affine["top"] <= (y+Fraction(1,2))*stride < affine["top"]+affine["rh"]]
        ordered = sorted(valid, key=lambda p: (((p[1]+Fraction(1,2))*stride-cx)**2+((p[0]+Fraction(1,2))*stride-cy)**2, p[0], p[1]))
        _need(bool(ordered), "FLAT_GRID_CAPACITY")
        y, x = ordered[0]
        options[stride] = ([p for p in ordered if abs(p[0]-y) <= 1 and abs(p[1]-x) <= 1], ordered)
    for full in (False, True):
        for stride in (preferred, 12-preferred):
            for y, x in options[stride][int(full)]:
                if (stride, y, x) not in used:
                    used.add((stride, y, x))
                    return stride, y, x, cx, cy
    raise BridgeHold("FLAT_GRID_CAPACITY")


def compile_task_supervision(envelope):
    try:
        _json_guard(envelope)
    except (BridgeHold, UnicodeError, RecursionError) as error:
        count = len(envelope.get("objects", [])) if type(envelope) is dict and type(envelope.get("objects")) is list else 0
        return {"schema": "EITS_M4_SPARSE_SUPERVISION_2", "evidence_scope": "SYNTHETIC_ONLY", "status": "HOLD",
                "original": None, "original_fingerprint": None, "original_withheld_outside_transport_contract": True,
                "protected_claims": {}, "entries": [], "negative_runs": [], "accounting": [],
                "holds": [{"code": error.code if isinstance(error, BridgeHold) else "JSON_TRANSPORT", "object_id": None}],
                "counts": {"original_objects": count, "accounted_objects": 0, "positive_sparse_elements": 0, "known_negative_elements": 0},
                "training_authorized_by_bridge": False, "independent_gold_by_bridge": False, "physical_qualified": False,
                "dispatch": {"forward": False, "optimizer": False, "reason": "OUTSIDE_BOUNDED_INPUT_CONTRACT"}}
    original = copy.deepcopy(envelope)
    entries, holds, accounting = [], [], []
    result = {"schema": "EITS_M4_SPARSE_SUPERVISION_2", "evidence_scope": "SYNTHETIC_ONLY",
              "original": original, "original_fingerprint": canonical_sha(original), "protected_claims": copy.deepcopy(envelope.get("claims", {})) if type(envelope) is dict else {},
              "entries": entries, "negative_runs": [], "holds": holds, "accounting": accounting,
              "training_authorized_by_bridge": False, "independent_gold_by_bridge": False, "physical_qualified": False}
    objects = envelope.get("objects", []) if type(envelope) is dict else []
    if type(objects) is list:
        accounting.extend({"index": i, "object_id": o.get("id") if type(o) is dict else None, "status": "UNPROCESSED"} for i, o in enumerate(objects))
    try:
        by_id = _validate(envelope)
        task = envelope["task"]
        if task == "flat4" and envelope["target_family"] == "scnn_frozen": raise BridgeHold("SCNN_FLAT4_HEAD_GAP")
        _need(task == "flat4" or envelope["target_family"] == "scnn_frozen", "ENTITY_NOT_FLAT4_TARGET")
        roi = envelope["roi"]
        affine = affine_plan(envelope["native_wh"], envelope["profile"]["target_hw"], roi["bbox"] if roi else None,
                             "ties_even" if task == "flat4" else "half_up")
        result["bindings"] = {"task": task, "target_family": envelope["target_family"], "identity": copy.deepcopy(envelope["identity"]), "pins": copy.deepcopy(envelope["pins"]), "profile": copy.deepcopy(envelope["profile"])}
        result["affine"] = {k: ([int(v) for v in value] if k == "roi" else [value.numerator, value.denominator] if isinstance(value, Fraction) else value) for k, value in affine.items()}
        seen, used, row_indices = set(), set(), set()
        def emit(head, channel, y, x, value, oid):
            value = Fraction(value)
            entries.append({"head": head, "channel": channel, "row": int(y), "col": int(x), "value": float(value), "rational": [value.numerator, value.denominator], "mask": True, "object_id": oid})
        for index, obj in enumerate(objects):
            record = accounting[index]; kind = obj["kind"]
            relevant = {"flat4": {"flat_detection"}, "coarse": {"vehicle", "rider", "head"}, "helmet": {"head"}, "plate": {"plate"}, "ocr": {"ocr_row"}}[task]
            if kind not in relevant:
                record["status"] = "CONTEXT_ONLY"; continue
            if kind == "ocr_row":
                _need(roi is not None and roi['entity_id'] == obj['id'] and not row_indices, "OCR_SINGLE_ROW_ROI_IDENTITY")
                _need(obj.get('bbox') is not None and obj.get('visibility') in ('VISIBLE','PARTIALLY_VISIBLE'), "OCR_ROW_GEOMETRY_UNKNOWN")
                row_box = _box(obj['bbox'],envelope['native_wh'])
                _need(roi['bbox'][0] <= row_box[0] < row_box[2] <= roi['bbox'][2]
                      and roi['bbox'][1] <= row_box[1] < row_box[3] <= roi['bbox'][3], "ROI_REPRESENTABILITY")
                literal = obj.get("literal")
                _need(literal is None or type(literal) is str and len(literal.encode()) <= 40 and "\x00" not in literal, "LITERAL_BOUND")
                _need(obj.get("target_text", literal) == literal, "NO_SILENT_NORMALIZATION")
                parent = by_id.get(obj.get("parent_id"))
                reasons = []
                if parent is None or obj.get("association") != "CONFIRMED": reasons.append("OCR_PARENT_UNKNOWN")
                if obj.get("readability") != "READABLE": reasons.append("OCR_READABILITY_UNKNOWN")
                if obj.get("row_order") != "TOP_TO_BOTTOM": reasons.append("OCR_ROW_ORDER_UNKNOWN")
                if literal is None or not literal: reasons.append("READABLE_TEXT_MISSING")
                if literal and any(c not in CTC_ALPHABET for c in literal): reasons.append("OCR_LITERAL_ALPHABET_GAP")
                length = len(literal or "")+sum(a == b for a, b in zip(literal or "", (literal or "")[1:]))
                if length > 40: reasons.append("CTC_ALIGNMENT_PATH")
                row = obj.get("row_index")
                _need(type(row) is int and row in (0, 1) and row not in row_indices, "OCR_ROW_INDEX")
                row_indices.add(row)
                record.update(status="HELD" if reasons else "ELIGIBLE", literal=literal, target=None if reasons else literal,
                              ctc_indices=None if reasons else [CTC_ALPHABET.index(c) for c in literal], ctc_min_path=length, ctc_input_length=40, row_index=row, ctc_mask=not reasons)
                holds.extend({"code": reason, "object_id": obj["id"]} for reason in reasons)
                continue
            if obj.get("visibility", "UNKNOWN") not in ("VISIBLE", "PARTIALLY_VISIBLE") or obj.get("bbox") is None:
                record["status"] = "HELD"; holds.append({"code": "GEOMETRY_VISIBILITY_UNKNOWN", "object_id": obj["id"]}); continue
            box = _box(obj["bbox"], envelope["native_wh"])
            if task in ("helmet", "plate"):
                _need(roi is not None, "ROI_REQUIRED")
                _need(roi["bbox"][0] <= box[0] < box[2] <= roi["bbox"][2] and roi["bbox"][1] <= box[1] < box[3] <= roi["bbox"][3], "ROI_REPRESENTABILITY")
            if task == "helmet":
                _need(roi["entity_id"] == obj["id"], "SINGLE_HEAD_ROI_REQUIRED")
                label = obj.get("class_name")
                if label is None:
                    record["status"] = "HELD"; holds.append({"code": "HELMET_CLASS_UNKNOWN", "object_id": obj["id"]}); continue
                _need(label in ("helmet", "no_helmet", "unverifiable"), "HELMET_CLASS_VALUE")
                _need(not seen, "HELMET_SINGLE_HEAD_BOUND")
                seen.add(obj["id"]); emit("logits", ("helmet", "no_helmet", "unverifiable").index(label), 0, 0, 1, obj["id"])
                if obj.get("association") != "CONFIRMED": holds.append({"code": "HELMET_PARENT_UNKNOWN", "object_id": obj["id"]})
            elif task == "flat4":
                _need(obj.get("class_name") in FLAT_CLASSES, "FLAT4_CLASS")
                stride, y, x, cx, cy = _reserve(box, affine, used)
                px, py = (x+Fraction(1,2))*stride, (y+Fraction(1,2))*stride
                bx1, by1 = _point(box[0], box[1], affine); bx2, by2 = _point(box[2], box[3], affine)
                head = "stride"+str(stride)
                emit(head, FLAT_CLASSES.index(obj["class_name"]), y, x, 1, obj["id"])
                for channel, value in enumerate(((px-bx1)/stride, (py-by1)/stride, (bx2-px)/stride, (by2-py)/stride), 4): emit(head, channel, y, x, value, obj["id"])
                record["quality_mask"] = True; record["quality_target_policy"] = "DETACHED_RESERVED_RAW_IOU_AT_FUTURE_LOSS"
            else:
                stride = 8 if kind in ("vehicle", "plate") else 4
                cx, cy = _point((box[0]+box[2])/2, (box[1]+box[3])/2, affine)
                y, x = cy//stride, cx//stride
                _need((kind, y, x) not in seen, "SCNN_SAME_CATEGORY_CELL_COLLISION")
                seen.add((kind, y, x))
                if kind == "vehicle":
                    _need(obj.get("subtype", "unknown") in ("motorcycle", "car", "bus", "truck", "bicycle", "other", "unknown"), "VEHICLE_SUBTYPE")
                    vals = {0: 1, 2: (box[2]-box[0])*affine["sx"]/8, 3: (box[3]-box[1])*affine["sy"]/8, 4: cx/8-x, 5: cy/8-y}
                    if obj.get("subtype", "unknown") != "unknown": vals[1] = int(obj["subtype"] == "motorcycle")
                    contact = obj.get("observations", {}).get("ground_contact", {})
                    if contact.get("status") == "observed":
                        _need(set(contact) == {"status", "point", "record_sha256"} and _sha(contact["record_sha256"]), "OBSERVED_CONTACT_PROVENANCE")
                        p = contact["point"]
                        _need(type(p) is list and len(p) == 2 and all(type(v) is int for v in p) and box[0] <= p[0] <= box[2] and box[1] <= p[1] <= box[3], "OBSERVED_CONTACT_BOUNDS")
                        gx, gy = _point(*p, affine); vals[6], vals[7] = (gx-cx)/8, (gy-cy)/8
                    head = "vehicle_head"
                elif kind in ("rider", "head"):
                    start = 0 if kind == "rider" else 5
                    vals = {start: 1, start+1: (box[2]-box[0])*affine["sx"]/4, start+2: (box[3]-box[1])*affine["sy"]/4, start+3: cx/4-x, start+4: cy/4-y}
                    if kind == "rider" and obj.get("association") != "CONFIRMED": holds.append({"code": "RIDER_VEHICLE_PARENT_UNKNOWN", "object_id": obj["id"]})
                    if kind == "head":
                        parent = by_id.get(obj.get("parent_id"))
                        chain = parent is not None and obj.get("association") == "CONFIRMED" and parent.get("association") == "CONFIRMED" and parent.get("parent_id") in by_id
                        if chain and parent.get("bbox") is not None:
                            b = _box(parent["bbox"], envelope["native_wh"]); rx, ry = _point((b[0]+b[2])/2, (b[1]+b[3])/2, affine)
                            vals[10], vals[11] = (rx-cx)/4, (ry-cy)/4
                        else: holds.append({"code": "HEAD_PARENT_CHAIN_UNKNOWN", "object_id": obj["id"]})
                        visibility = obj.get("observations", {}).get("head_visibility", {})
                        if visibility.get("status") in ("full_visible", "partial_visible"):
                            _need(set(visibility) == {"status", "record_sha256"} and _sha(visibility["record_sha256"]), "HEAD_VISIBILITY_PROVENANCE")
                            vals[12] = int(visibility["status"] == "full_visible")
                    head = "rider_head"
                else:
                    _need(roi["entity_id"] == obj.get("parent_id") and obj.get("association") == "CONFIRMED" and by_id[roi["entity_id"]]["kind"] == "vehicle", "PLATE_VEHICLE_PARENT_UNKNOWN")
                    vals, head = {0: 1}, "corners"
                    status = obj.get("corner_status", "unobserved")
                    _need(status in ("observed", "unobserved"), "CORNER_STATUS")
                    if status == "observed":
                        _quad(obj.get("corners"), box)
                        for i, p in enumerate(obj["corners"]):
                            qx, qy = _point(*p, affine); vals[1+2*i], vals[2+2*i] = (qx-(8*x+4))/8, (qy-(8*y+4))/8
                    else: _need(obj.get("corners") is None, "BBOX_IS_NOT_QUAD")
                    readability = obj.get("readability", "UNKNOWN")
                    _need(readability in ("READABLE", "UNREADABLE", "UNKNOWN"), "READABILITY_STATE")
                    if readability != "UNKNOWN": vals[9] = int(readability == "READABLE")
                for channel, value in vals.items(): emit(head, channel, y, x, value, obj["id"])
            record["status"] = "ELIGIBLE"
        if row_indices: _need(row_indices == set(range(len(row_indices))), "OCR_ROW_ORDER_NONCONTIGUOUS")
        if _known_negative(envelope) and task in ("coarse", "plate"):
            specs = [("vehicle_head", 0, 8), ("rider_head", 0, 4), ("rider_head", 5, 4)] if task == "coarse" else [("corners", 0, 8)]
            result["negative_runs"] = _background(envelope, affine, specs)
        elif envelope["coverage"]["negative_authorization"] == "reviewed_background":
            holds.append({"code": "BACKGROUND_REVIEW_BINDING_WITHHELD", "object_id": None})
        result["status"] = "PARTIAL_PLAN_WITH_HOLDS" if holds else "SPARSE_PLAN_SYNTHETIC"
    except (BridgeHold, TypeError, KeyError, ValueError, OverflowError, AttributeError) as error:
        result["status"] = "HOLD"
        holds.append({"code": error.code if isinstance(error, BridgeHold) else "MALFORMED_BOUNDED_FIELD", "detail": str(error), "object_id": None})
        entries.clear(); result["negative_runs"] = []
        for record in accounting:
            record["status"] = "BLOCKED_WHOLE_SAMPLE"
            if 'ctc_mask' in record:
                record.update(ctc_mask=False,target=None,ctc_indices=None)
            if 'quality_mask' in record: record['quality_mask'] = False
    result["counts"] = {"original_objects": len(accounting), "accounted_objects": sum(r["status"] != "UNPROCESSED" for r in accounting),
                        "positive_sparse_elements": len(entries), "known_negative_elements": sum(r["count"] for r in result["negative_runs"])}
    result["original_unchanged"] = original == envelope
    result["mask_default"] = False
    result["fixture_record_sha256"] = result["original_fingerprint"]
    result["objective_count"] = (len(entries)+result["counts"]["known_negative_elements"]+
                                 sum(bool(r.get("ctc_mask")) for r in accounting))
    result["dispatch"] = {"forward": result["status"] != "HOLD" and result["objective_count"] > 0,
                          "optimizer": False,
                          "reason": "SYNTHETIC_OBJECTIVE_PLAN_ONLY" if result["objective_count"] else "ENTIRELY_UNSUPERVISED_SKIP_OBJECTIVE_FORWARD",
                          "camera_input_only_temporal": "REQUIRES_SEPARATE_ADMITTED_STATE_CONTRACT_NO_SEMANTIC_TARGETS"}
    return result


def validate_group_lineage(groups, records):
    """Group-before-derivative/physical aliases, không nhóm lại dữ liệu."""
    _json_guard({'groups':groups,'records':records})
    _need(type(groups) is list and len(groups) <= 64 and type(records) is list and len(records) <= 64, "GROUP_RECORD_BOUND")
    by_id, keys, holds = {}, {}, []
    for group in groups:
        _need(type(group) is dict and set(group) == {"group_id", "split", "physical_key"} and _text(group["group_id"]) and group["group_id"] not in by_id, "GROUP_FIELDS_DUPLICATE")
        _need(group["split"] in ("train", "dev", "test") and type(group["physical_key"]) is dict and set(group["physical_key"]) == {"camera", "site", "session", "video"}, "GROUP_PROVENANCE_FIELDS")
        by_id[group["group_id"]] = group
        physical = tuple(group["physical_key"][k] for k in ("camera", "site", "session", "video"))
        if all(_text(v) for v in physical): keys.setdefault(physical, []).append(group)
        else: holds.append("GROUP_PROVENANCE_INCOMPLETE")
    for aliases in keys.values():
        if len(aliases) > 1:
            holds.append("GROUP_ALIAS_ACROSS_SPLITS" if len({g["split"] for g in aliases}) > 1 else "GROUP_ALIAS_NOT_INDEPENDENT")
    members = {}
    for row in records:
        _need(type(row) is dict and set(row) == {"record_id", "group_id", "split", "derivative_of"} and _text(row["record_id"]) and row["record_id"] not in members, "MEMBERSHIP_FIELDS_DUPLICATE")
        _need(_text(row["group_id"]) and row["group_id"] in by_id and row["split"] == by_id[row["group_id"]]["split"], "GROUP_SPLIT_BINDING")
        _need(row["derivative_of"] is None or _text(row["derivative_of"]), "DERIVATIVE_ID_TYPE")
        members[row["record_id"]] = row
    for row in records:
        parent = row["derivative_of"]
        if parent is not None:
            _need(parent in members and members[parent]["group_id"] == row["group_id"] and members[parent]["split"] == row["split"], "DERIVATIVE_GROUP_LEAKAGE")
    for row in records:
        parent = row["derivative_of"]
        seen = {row["record_id"]}
        while parent is not None:
            _need(parent not in seen, "DERIVATIVE_CYCLE")
            seen.add(parent); parent = members[parent]["derivative_of"]
    return {"scope": "SYNTHETIC_ONLY", "holds": sorted(set(holds)), "records_accounted": len(records),
            "group_count_declared": len(groups), "independence_qualified": False, "original_fingerprint": canonical_sha({"groups": groups, "records": records})}
