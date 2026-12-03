"""Package 3 bounded HOST pipeline for declared synthetic RGB8 fixtures only.

The released P1 integer backend and P2 adapter remain unchanged. This conductor
owns source identity *before* preprocessing; ROI models are stateless. Cold here
means invalidated publication continuity, not execution of the coarse P4 model.
Zero-weight fixture heads prove plumbing, never recognition or calibration.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
import math
from pathlib import Path
import platform
import re
import tempfile
from threading import Lock
from time import perf_counter_ns
from types import MappingProxyType

import numpy as np

from .dev_graphs import load_dev_graph_tables, owned_json
from .executed_preprocess import preprocess_coarse, preprocess_roi
from .model import IntegerGraphModel, make_synthetic_parameter_binding
from .numeric_package import load_numeric_packages
from .roi_s32_adapter import (NumericOpenError, SyntheticRoiAdapter,
    load_synthetic_profile, make_head_request)
from .synthetic_frames import (CANONICALIZATION, DEMO_CONFIG_SHA256,
    canonical_bytes, canonical_sha256, generate_frame, read_fixture,
    validate_frame, write_fixture)

ROLES = ("ocr", "helmet")
DIFFERENCES = {
    "predecessor": "Package 1 integer execution and Package 2 atomic ROI adapter",
    "new_contract": True,
    "changes": ["Reserve source identity before preprocessing or inference",
                "Execute pinned coarse RGB8 and P0 ROI preprocessing",
                "Publish one bounded whole-frame synthetic event after all heads pass",
                "Keep HOST measurements separate from deterministic event bytes"],
    "unchanged": ["All accepted P1/P2 artifacts including deferred preprocessing declarations",
                  "Real scales VALUE_UNSET; real package decoder admission NUMERIC_OPEN"],
    "not_claimed": ["Recognition quality", "Training", "Realtime", "Board", "Coarse P4 inference"]}


def _sha(raw):
    return hashlib.sha256(raw).hexdigest()


def _object(schema, **fields):
    return {"schema": schema, "version": 1, "scope": "DEV_DEMO",
            "canonicalization": dict(CANONICALIZATION),
            "differences_from_predecessor": owned_json(DIFFERENCES), **fields}


def _decimal(value, bits, *, positive=False):
    if (type(value) is not str or len(value) > 20 or
            re.fullmatch(r"0|[1-9][0-9]*", value) is None or
            int(value) >= 1 << bits or (positive and int(value) == 0)):
        raise ValueError("IDENTITY_CANONICAL_DECIMAL")
    return int(value)


def _config(value):
    value = owned_json(value)
    if canonical_sha256(value) != DEMO_CONFIG_SHA256:
        raise ValueError("DEMO_CONFIG_IDENTITY")
    return value


def _models(config):
    graphs, packages = load_dev_graph_tables(), load_numeric_packages()
    models = {}
    for role in ROLES:
        declaration = config["models"][role]
        graph = graphs[declaration["graph_id"]]
        package = packages[declaration["graph_id"]]
        recipe = declaration["parameter_recipe"]
        layers = {}
        for node in graph["layers"]:
            if node["op"] != "conv2d":
                if node["op"] in ("conv2d_spike_accumulate", "recurrent_lif", "add_requant_align"):
                    raise ValueError("STATELESS_ROI_FIXTURE_REQUIRED")
                continue
            channels = node["output_shape_chw"][0]
            values = {"weights": np.zeros((channels,
                node["input_shape_chw"][0] // node["groups"], *node["kernel_hw"]), dtype=np.int8)}
            if node["bias"]:
                values["bias"] = np.zeros(channels, dtype=np.int32)
                if node["name"] == declaration["head_id"]:
                    values["bias"][recipe["head_bias_class"]] = recipe["head_bias_value"]
            if node["requant"]:
                values["multipliers"] = np.full(channels, recipe["requant_multiplier_u24"], dtype=np.uint32)
                values["shifts"] = np.full(channels, recipe["requant_shift"], dtype=np.uint8)
            layers[node["name"]] = values
        binding = make_synthetic_parameter_binding(graph, package, layers,
            fixture_id=declaration["parameter_fixture_id"])
        model = IntegerGraphModel(graph, package, binding)
        if (model.has_state or model.graph_sha256 != declaration["graph_sha256"] or
                model.package_sha256 != declaration["package_sha256"]):
            raise ValueError("DEMO_MODEL_IDENTITY")
        models[role] = model
    return models, packages


@dataclass(frozen=True)
class FrameOutcome:
    accepted: bool
    event_bytes: bytes | None
    error: dict | None
    timings_ns: object


@dataclass(frozen=True)
class _SourceFailure:
    reason: str


@dataclass(frozen=True)
class DemoRun:
    report: dict
    event_bytes: tuple[bytes, ...]


class HostConductor:
    """Single-owner in-memory transaction; no filesystem sink or hidden eviction.

    Caller supplies the expected source/job authority. Hash bindings detect stage
    mixups; they are not authentication against malicious code in this process.
    A full error ledger seals admission and returns ERROR_HISTORY_CAPACITY without
    replacing prior evidence. Explicit reset requires a new conductor instance.
    """
    def __init__(self, config, *, limits=None):
        self._config = _config(config)
        self._limits = dict(self._config["limits"])
        if limits is not None:
            if type(limits) is not dict or not set(limits) <= set(self._limits):
                raise ValueError("LIMIT_FIELDS")
            for name, value in limits.items():
                if type(value) is not int or not 1 <= value <= self._limits[name]:
                    raise ValueError("LIMIT_MAY_ONLY_DECREASE")
                self._limits[name] = value
        self._execution = _object("EITS_HOST_EXECUTION_1", config_sha256=DEMO_CONFIG_SHA256,
                                  limits=dict(self._limits))
        self._models, self._packages = _models(self._config)
        self._adapter = SyntheticRoiAdapter(load_synthetic_profile(),
            scope=self._config["adapter_fixture"]["scope"])
        self._lock = Lock()
        self._history, self._jobs = set(), set()
        self._events, self._errors = (), ()
        self._last = None
        self._cold_required = True
        self._context = None

    def events_bytes(self):
        with self._lock:
            return self._events

    def errors(self):
        with self._lock:
            return tuple(json.loads(raw) for raw in self._errors)

    def state_snapshot(self):
        with self._lock:
            return {"history_count": len(self._history), "queue_count": len(self._events),
                    "job_count": len(self._jobs), "error_count": len(self._errors),
                    "source_frames": tuple(sorted(self._history)), "job_ids": tuple(sorted(self._jobs)),
                    "cold_required": self._cold_required,
                    "last_epoch": None if self._last is None else str(self._last[0])}

    def _reserve(self, identity, jobs):
        if type(identity) is not dict or set(identity) != {"source_id", "frame_id", "epoch"}:
            raise ValueError("SOURCE_IDENTITY_FIELDS")
        if identity["source_id"] != self._config["source"]["id"]:
            raise ValueError("SOURCE_IDENTITY")
        frame = _decimal(identity["frame_id"], 64)
        epoch = _decimal(identity["epoch"], 32, positive=True)
        source_key = (identity["source_id"], identity["frame_id"])
        if source_key in self._history:
            raise ValueError("FRAME_REPLAY_ACROSS_EPOCHS")
        if self._last is not None:
            old_epoch, old_frame = self._last
            if epoch < old_epoch or (epoch == old_epoch and frame <= old_frame):
                raise ValueError("FRAME_OR_EPOCH_REORDER")
        if len(self._history) >= self._limits["history"]:
            raise ValueError("SOURCE_HISTORY_CAPACITY")
        if len(self._events) >= self._limits["queue"]:
            raise ValueError("OUTPUT_QUEUE_CAPACITY")
        cold = self._cold_required or self._last is None or (epoch, frame - 1) != self._last
        # Once a bounded source identity is admitted, even malformed/replayed
        # job metadata consumes it. Correcting a job cannot silently replay pixels.
        self._history.add(source_key)
        self._last = (epoch, frame)
        self._cold_required = True
        jobs = owned_json(jobs)
        if type(jobs) is not dict or set(jobs) != set(ROLES):
            raise ValueError("FRAME_JOB_SET")
        ids = []
        for role in ROLES:
            job = jobs[role]
            if type(job) is not dict or set(job) != {"job_id", "candidate_id", "lease_id", "generation"}:
                raise ValueError("JOB_IDENTITY_FIELDS")
            for key, bits in (("job_id", 32), ("candidate_id", 64), ("lease_id", 64), ("generation", 32)):
                _decimal(job[key], bits, positive=True)
            ids.append(job["job_id"])
        if len(set(ids)) != len(ids) or any(job in self._jobs for job in ids):
            raise ValueError("JOB_REPLAY")
        if len(self._jobs) + len(ids) > self._limits["jobs"]:
            raise ValueError("JOB_HISTORY_CAPACITY")
        self._jobs.update(ids)
        if cold:
            self._adapter.abort("source_cold_or_discontinuity")
        self._cold_required = True  # Pending until the entire publication commits.
        return cold, jobs

    def _binding(self, frame, jobs):
        return {"identity": frame.identity, "rgb8_sha256": _sha(frame.payload),
                "recipe_sha256": frame.recipe_sha256,
                "jobs": jobs}

    def _check_frame(self, frame, identity, jobs):
        validate_frame(frame, expected_identity=identity)
        if canonical_bytes(self._binding(frame, jobs)) != self._context:
            raise ValueError("SOURCE_CHANGED_BETWEEN_STAGES")

    def _preprocess(self, frame):
        result = {"coarse": preprocess_coarse(frame.payload, frame.width, frame.height)}
        for role in ROLES:
            result[role] = preprocess_roi(frame.payload, frame.width, frame.height,
                graph_id=self._config["models"][role]["graph_id"],
                bbox=tuple(self._config["rois"][role]))
        result["_binding"] = self._context
        return result

    def _check_preprocessed(self, result):
        if type(result) is not dict or set(result) != {"coarse", *ROLES, "_binding"} or result["_binding"] != self._context:
            raise ValueError("PREPROCESS_SOURCE_BINDING")
        source = json.loads(self._context)
        for role in ("coarse", *ROLES):
            value = result[role]
            receipt = value.receipt
            expected_graph = ("perception_coarse_dev_v1" if role == "coarse"
                              else self._config["models"][role]["graph_id"])
            expected_roi = None if role == "coarse" else self._config["rois"][role]
            if (receipt["graph_id"] != expected_graph or receipt["roi_xyxy"] != expected_roi or
                    receipt["source_wh"] != [self._config["source"]["width"], self._config["source"]["height"]]):
                raise ValueError("PREPROCESS_ROUTE_BINDING")
            if (receipt["source_rgb_sha256"] != source["rgb8_sha256"] or
                    receipt["tensor_sha256"] != _sha(value.tensor_chw.tobytes(order="C"))):
                raise ValueError("PREPROCESS_TENSOR_BINDING")
            if role in ROLES and (list(value.tensor_chw.shape) != self._config["models"][role]["input_shape_chw"] or
                    value.tensor_chw.dtype != np.int8 or
                    receipt["graph_sha256"] != self._models[role].graph_sha256):
                raise ValueError("PREPROCESS_INPUT_CONTRACT")

    def _infer(self, preprocessed):
        result = {role: self._models[role].forward(preprocessed[role].tensor_chw) for role in ROLES}
        result["_binding"] = self._context
        result["_input_tensor_sha256"] = {role: preprocessed[role].receipt["tensor_sha256"] for role in ROLES}
        return result

    def _check_inferred(self, result, preprocessed):
        if (type(result) is not dict or set(result) != {*ROLES, "_binding", "_input_tensor_sha256"} or
                result["_binding"] != self._context or result["_input_tensor_sha256"] !=
                {role: preprocessed[role].receipt["tensor_sha256"] for role in ROLES}):
            raise ValueError("INFERENCE_SOURCE_BINDING")

    def _adapt(self, frame, preprocessed, inferred, jobs):
        requests = []
        for role in ROLES:
            spec = self._config["models"][role]
            scores = inferred[role].outputs[spec["head_id"]]
            requests.append(make_head_request(self._packages[spec["graph_id"]], spec["head_id"],
                identity={**jobs[role], "frame_id": frame.frame_id, "epoch": frame.epoch},
                parameters_sha256=self._models[role].parameters_sha256,
                expected_payload_sha256=_sha(scores.astype("<i4", copy=False).tobytes(order="C"))))
        self._adapter.begin_frame(frame_id=frame.frame_id, epoch=frame.epoch, requests=tuple(requests))
        for role in ROLES:
            self._adapter.stage_integer_result(jobs[role]["job_id"], self._models[role], inferred[role])
        return self._adapter.prepare_frame()

    def _event_bytes(self, frame, preprocessed, prepared, jobs, cold):
        outputs = {}
        for role in ROLES:
            job_id = jobs[role]["job_id"]
            decoded, packet = prepared.decodes[job_id], prepared.packets[job_id]
            outputs[role] = {"job_id": job_id, "flags": decoded.flags,
                "minimum_raw_margin": decoded.minimum_raw_margin, "packet_sha256": _sha(packet.wire),
                "head_schema_version": 1, "package_sha256": self._models[role].package_sha256,
                "parameters_sha256": self._models[role].parameters_sha256}
            outputs[role].update({"text": decoded.text} if role == "ocr" else {"class_index": decoded.class_index})
        return canonical_bytes(_object("EITS_HOST_SYNTHETIC_EVENT_1", synthetic=True,
            quality_qualified=False, training_authorized=False, product_gates_closed=0,
            identity=frame.identity, source={"rgb8_sha256": _sha(frame.payload), "recipe_sha256": frame.recipe_sha256},
            source_binding=json.loads(self._context), cold_start=cold,
            execution=self._execution, outputs=outputs,
            preprocessing={"status": "EXECUTED_SYNTHETIC_ORACLE_SCOPE",
                "historical_declarations": "Unchanged P1/P2 deferred flags superseded only by this Package3 receipt",
                **{role: preprocessed[role].receipt for role in ("coarse", *ROLES)}}))

    def _outcome_to_event(self, frame, preprocessed, prepared, jobs, cold):
        return self._event_bytes(frame, preprocessed, prepared, jobs, cold)

    def process(self, frame, *, expected_identity, jobs):
        if not self._lock.acquire(blocking=False):
            raise RuntimeError("CONDUCTOR_CONCURRENT_ACCESS")
        start, timings, stage = perf_counter_ns(), {}, "source"
        identity = None
        try:
            if len(self._errors) >= self._limits["errors"]:
                raise ValueError("ERROR_HISTORY_CAPACITY")
            identity = owned_json(expected_identity)
            cold, jobs = self._reserve(identity, jobs)
            if type(frame) is _SourceFailure:
                raise ValueError(frame.reason)
            validate_frame(frame, expected_identity=identity)
            if (frame.width, frame.height) != (self._config["source"]["width"], self._config["source"]["height"]):
                raise ValueError("SOURCE_CONFIG_DIMENSIONS")
            self._context = canonical_bytes({"identity": identity, "jobs": jobs,
                "rgb8_sha256": _sha(frame.payload), "recipe_sha256": frame.recipe_sha256})
            timings["source"] = perf_counter_ns() - start
            stage, tick = "preprocess", perf_counter_ns()
            preprocessed = self._preprocess(frame)
            self._check_frame(frame, identity, jobs)
            self._check_preprocessed(preprocessed)
            timings[stage] = perf_counter_ns() - tick
            stage, tick = "inference", perf_counter_ns()
            inferred = self._infer(preprocessed)
            self._check_frame(frame, identity, jobs)
            self._check_preprocessed(preprocessed)
            self._check_inferred(inferred, preprocessed)
            timings[stage] = perf_counter_ns() - tick
            stage, tick = "roi_decoder", perf_counter_ns()
            prepared = self._adapt(frame, preprocessed, inferred, jobs)
            self._check_frame(frame, identity, jobs)
            if (prepared.state_stats["frame_id"] != identity["frame_id"] or
                    prepared.state_stats["epoch"] != identity["epoch"] or
                    set(prepared.packets) != {jobs[role]["job_id"] for role in ROLES}):
                raise ValueError("ADAPTER_FRAME_BINDING")
            timings[stage] = perf_counter_ns() - tick
            stage, tick = "output", perf_counter_ns()
            event = self._outcome_to_event(frame, preprocessed, prepared, jobs, cold)
            self._check_frame(frame, identity, jobs)
            if type(event) is not bytes or event != HostConductor._event_bytes(
                    self, frame, preprocessed, prepared, jobs, cold):
                raise ValueError("OUTPUT_TRANSACTION_BINDING")
            # Allocate the whole queue before commit. After the adapter succeeds,
            # publishing one immutable tuple assignment cannot expose half a frame.
            next_events = self._events + (event,)
            self._adapter.commit(prepared, downstream_committed=True)
            self._events = next_events
            self._cold_required = False
            timings[stage] = perf_counter_ns() - tick
            timings["total"] = perf_counter_ns() - start
            return FrameOutcome(True, event, None, MappingProxyType(timings))
        except Exception as exc:
            self._adapter.abort("conductor_frame_rejected")
            self._cold_required = True
            names = {"source": "SOURCE_REJECTED", "preprocess": "PREPROCESS_REJECTED",
                     "inference": "INFERENCE_REJECTED", "roi_decoder": "ADAPTER_REJECTED", "output": "OUTPUT_REJECTED"}
            code = "NUMERIC_OPEN" if isinstance(exc, NumericOpenError) else names[stage]
            # Exception class/reason are diagnostics only, never event identities.
            error = _object("EITS_HOST_FRAME_ERROR_1", stage=stage, code=code,
                reason=str(exc), exception_type=type(exc).__name__, identity=identity,
                recorded=len(self._errors) < self._limits["errors"])
            if error["recorded"]:
                self._errors += (canonical_bytes(error),)
            timings["total"] = perf_counter_ns() - start
            return FrameOutcome(False, None, error, MappingProxyType(timings))
        finally:
            self._context = None
            self._lock.release()


def run_demo(config, *, source_mode=None, fixture_root=None):
    config = _config(config)
    if source_mode is not None and source_mode not in config["source"]["allowed_modes"]:
        raise ValueError("DEMO_SOURCE_MODE")
    fixture_root = Path(fixture_root) if fixture_root is not None else Path(tempfile.mkdtemp(prefix="eits-package3-fixtures-"))
    fixture_root = fixture_root.resolve()
    repository = Path(__file__).resolve().parents[2]
    if fixture_root == repository or repository in fixture_root.parents:
        raise ValueError("DEMO_FIXTURES_MUST_BE_OUTSIDE_REPOSITORY")
    fixture_root.mkdir(parents=True, exist_ok=True)
    conductor = HostConductor(config)
    outcomes, measures, correct = [], [], 0
    start = perf_counter_ns()
    for descriptor in config["frames"]:
        tick = perf_counter_ns()
        identity = {key: descriptor[key] for key in ("source_id", "frame_id", "epoch")}
        mode = source_mode or descriptor["source_mode"]
        try:
            frame = generate_frame(**identity, seed=descriptor["seed"],
                width=config["source"]["width"], height=config["source"]["height"])
            if mode == "fixture_file":
                path = fixture_root / ("frame-" + descriptor["frame_id"] + ".eits-synthetic")
                write_fixture(path, frame)
                frame = read_fixture(path, expected_identity=identity)
        except Exception as exc:
            # Preserve the actual source failure in the frame error ledger; the
            # conductor still consumes source/job identities before rejection.
            frame = _SourceFailure(type(exc).__name__ + ": " + str(exc))
        source_ns = perf_counter_ns() - tick
        result = conductor.process(frame, expected_identity=identity, jobs=descriptor["jobs"])
        outcomes.append(result)
        measures.append({"identity": identity, "source_mode": mode,
            "source_generation_and_io_ns": source_ns, "stages_ns": dict(result.timings_ns),
            "frame_latency_ns": perf_counter_ns() - tick})
        if result.accepted:
            event = json.loads(result.event_bytes)
            correct += int(event["outputs"]["ocr"]["text"] == config["expected"]["ocr_text"] and
                event["outputs"]["helmet"]["class_index"] == config["expected"]["helmet_class"])
    elapsed = perf_counter_ns() - start
    events = conductor.events_bytes()
    report = _object("EITS_HOST_SYNTHETIC_DEMO_REPORT_1", quality_qualified=False,
        synthetic=True, training_authorized=False, product_gates_closed=0, dataset_ready_changed=False,
        config_sha256=DEMO_CONFIG_SHA256,
        fixture_correctness={"expected_frames": len(config["frames"]), "correct_frames": correct,
            "incorrect_frames": len(events) - correct, "published_frames": len(events),
            "decoded_heads": 2 * len(events), "expected_ocr_text": config["expected"]["ocr_text"],
            "expected_helmet_class": config["expected"]["helmet_class"],
            "pixels_independent": True, "derivation": config["expected"]["derivation"]},
        host_measurements={"scope": "HOST_ONLY_NOT_REALTIME_OR_BOARD", "clock": "perf_counter_ns",
            "machine": {"system": platform.system(), "release": platform.release(), "machine": platform.machine(),
                        "processor": platform.processor(), "python": platform.python_version(), "numpy": np.__version__},
            "conditions": "Sequential CPU, no warmup, model construction excluded; source generation/file IO and all stages included; concurrent host load uncontrolled",
            "elapsed_ns": elapsed, "frame_measurements": measures,
            "throughput_published_frames_per_second": len(events) * 1_000_000_000 / elapsed},
        rejections={"count": len(outcomes) - len(events), "errors": [r.error for r in outcomes if not r.accepted]},
        deterministic_outputs={"comparison": "canonical event bytes only; timing excluded",
            "event_sha256": [_sha(raw) for raw in events], "concatenated_sha256": _sha(b"".join(events))},
        source_preprocessing={"status": "EXECUTED_SYNTHETIC_ORACLE_SCOPE",
            "oracle_sources": config["preprocessing"]["oracle_sources"],
            "routes": ["coarse_RGB8", "P0_helmet_RGB8", "P0_OCR_grayscale", "half_open_ROI"],
            "coarse_inference": "NOT_EXECUTED: coarse tensor receipt only; ROI graphs execute end-to-end",
            "historical_P1_P2_artifacts": "UNCHANGED; new Package3 receipts supersede execution deferral for these runs only"},
        pytest_acceptance_debt="OPEN_FOR_INDEPENDENT_NORMAL_MAC_TERMINAL_ACCEPTANCE_RUN")
    validate_demo_report(report)
    return DemoRun(report, events)


def _json_metadata_equal(actual, expected):
    """Compare native JSON without Python's bool/int/float equality coercion."""
    try:
        return canonical_bytes(owned_json(actual)) == canonical_bytes(owned_json(expected))
    except ValueError:
        return False


def validate_demo_report(report):
    """Fail closed on missing categories, contradictory counts or qualification."""
    try:
        if (type(report) is not dict or report["schema"] != "EITS_HOST_SYNTHETIC_DEMO_REPORT_1" or
                report["scope"] != "DEV_DEMO" or report["synthetic"] is not True or
                report["quality_qualified"] is not False or report["training_authorized"] is not False or
                type(report["product_gates_closed"]) is not int or report["product_gates_closed"] != 0 or
                not _json_metadata_equal(report["canonicalization"], CANONICALIZATION) or
                not _json_metadata_equal(report["differences_from_predecessor"], DIFFERENCES)):
            raise ValueError("DEMO_REPORT_SCOPE")
        correctness, host, rejects = (report[key] for key in ("fixture_correctness", "host_measurements", "rejections"))
        count_names = ("expected_frames", "correct_frames", "incorrect_frames", "published_frames", "decoded_heads")
        if any(type(correctness[key]) is not int or correctness[key] < 0 for key in count_names):
            raise ValueError("DEMO_REPORT_COUNTS")
        if type(rejects["count"]) is not int or rejects["count"] < 0 or type(rejects["errors"]) is not list:
            raise ValueError("DEMO_REPORT_REJECTIONS")
        # _object + process() produce these fields for every rejected outcome.
        # Validate each record, not just the aggregate rejection count.
        error_fields = {"schema", "version", "scope", "canonicalization",
                        "differences_from_predecessor", "stage", "code", "reason",
                        "exception_type", "identity", "recorded"}
        for error in rejects["errors"]:
            if type(error) is not dict or not error_fields <= set(error):
                raise ValueError("DEMO_REPORT_REJECTION_RECORD")
            if (any(type(error[key]) is not str or not error[key] for key in
                    ("schema", "scope", "stage", "code", "reason", "exception_type")) or
                    any(not error[key].strip() for key in
                        ("stage", "code", "reason", "exception_type")) or
                    error["schema"] != "EITS_HOST_FRAME_ERROR_1" or
                    type(error["version"]) is not int or error["version"] != 1 or
                    error["scope"] != "DEV_DEMO" or
                    type(error["canonicalization"]) is not dict or
                    not _json_metadata_equal(error["canonicalization"], CANONICALIZATION) or
                    type(error["differences_from_predecessor"]) is not dict or
                    not _json_metadata_equal(error["differences_from_predecessor"], DIFFERENCES) or
                    type(error["recorded"]) is not bool):
                raise ValueError("DEMO_REPORT_REJECTION_RECORD")
            # run_demo supplies three string identity fields. A rejection before
            # identity capture may have None; a full ledger may set recorded=False.
            identity = error["identity"]
            if identity is not None and (type(identity) is not dict or
                    set(identity) != {"source_id", "frame_id", "epoch"} or
                    any(type(value) is not str for value in identity.values())):
                raise ValueError("DEMO_REPORT_REJECTION_RECORD")
        if (correctness["correct_frames"] + correctness["incorrect_frames"] != correctness["published_frames"] or
                correctness["decoded_heads"] != 2 * correctness["published_frames"] or
                correctness["published_frames"] + rejects["count"] != correctness["expected_frames"] or
                rejects["count"] != len(rejects["errors"])):
            raise ValueError("DEMO_REPORT_COUNTS")
        if (type(host["elapsed_ns"]) is not int or host["elapsed_ns"] <= 0 or
                len(host["frame_measurements"]) != correctness["expected_frames"] or not host["machine"] or
                host["scope"] != "HOST_ONLY_NOT_REALTIME_OR_BOARD" or not host["conditions"]):
            raise ValueError("DEMO_REPORT_MEASUREMENT")
        throughput = host["throughput_published_frames_per_second"]
        if (type(throughput) not in (int, float) or not math.isfinite(throughput) or throughput < 0 or
                throughput != correctness["published_frames"] * 1_000_000_000 / host["elapsed_ns"]):
            raise ValueError("DEMO_REPORT_THROUGHPUT")
        for measured in host["frame_measurements"]:
            if (set(measured["identity"]) != {"source_id", "frame_id", "epoch"} or
                    measured["source_mode"] not in ("generator", "fixture_file") or
                    type(measured["source_generation_and_io_ns"]) is not int or measured["source_generation_and_io_ns"] < 0 or
                    type(measured["frame_latency_ns"]) is not int or measured["frame_latency_ns"] <= 0 or
                    type(measured["stages_ns"]) is not dict or "total" not in measured["stages_ns"] or
                    any(type(n) is not int or n < 0 for n in measured["stages_ns"].values()) or
                    measured["frame_latency_ns"] < measured["stages_ns"]["total"]):
                raise ValueError("DEMO_REPORT_LATENCY")
        if (len(report["deterministic_outputs"]["event_sha256"]) != correctness["published_frames"] or
                report["source_preprocessing"]["status"] != "EXECUTED_SYNTHETIC_ORACLE_SCOPE"):
            raise ValueError("DEMO_REPORT_EVIDENCE")
    except (KeyError, TypeError, AttributeError) as exc:
        raise ValueError("DEMO_REPORT_FIELDS") from exc
