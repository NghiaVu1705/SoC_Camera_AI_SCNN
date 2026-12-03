r"""Measure a trained dev graph on the held-out ``public_test`` role (never used for training or selection).

Uses the project's meters (``software.training.evaluate.make_meter``) and forward rule (``run_window``). The cell meters
count the positive cells of the TARGET OPTIONS given here; the defaults are the project rule (centre cell only), so to
compare with a run's DEV reports pass the options recorded in its summary.json (``--coarse-positive-cells``,
``--coarse-central-radius``, ``--coarse-max-box``, ``--plate-regression-cells``). ``--objects`` (coarse, object level)
and ``--e2e`` (plate decoding path) do not use targets, except that ``--coarse-max-box`` makes larger ground-truth boxes
ignore boxes there too. ``--split internal_validation`` measures the public dev role. Skipped records are counted in
every mode and named only by dataset and a hash of their sample id (CCPD ids encode plate characters).

    .venv/bin/python -B -m software.public_data.evaluate_public --task plate_roi128x192 --built <dir> \
        --state <best_model_state_DEV_ONLY.pt> --out <report.json>

``--graph perception_coarse_dev_v2`` measures weights of the Direction A coarse graph (``coarse_graph_v2``),
``--graph perception_coarse_dev_a90`` / ``perception_coarse_dev_a95`` those of a PM1-budgeted Direction A graph
(``coarse_graph_pm1``); the report's ``graph_id`` names the graph. Without it every task uses its v1 graph, as before.
``--box-encoding {linear,log}`` says how the size channels of coarse weights are encoded (Direction B/C weights:
``log``, ``coarse_box_b``). Without it the encoding recorded next to ``--state`` (the run's summary.json or start
record direction_b_options.json, or a qat_record.json) is used; a flag that contradicts the record is refused, and a state with no record is read as
``linear`` with a warning (audit fix 07/11/2026: the encoding is not inside the state file and the old default read
log-trained sizes as a few pixels without any error). The coarse reports record ``box_encoding``,
``box_encoding_source`` (record, argument or default_no_record) and ``box_encoding_record``. Under ``log`` the cell
meter's ``box_w_mae_px`` / ``box_h_mae_px`` are |delta ln(side/stride)| x stride, not pixels: every coarse metrics block
names the unit (``box_size_error_unit``) and, under ``log``, adds the error of the decoded sizes in pixels
(``box_w_mae_decoded_px`` / ``box_h_mae_decoded_px``). ``measure_coarse_objects(model=...)`` measures an already built
model (e.g. a QAT/INT8 model). ``--rc3-dev`` runs the project's accepted ``evaluate()`` on its own rows and decodes no
box, so it resolves no encoding and does not warn about a missing record.
"""
from __future__ import annotations

import argparse
from collections import Counter, defaultdict
import hashlib
import json
from pathlib import Path

import torch

from software.ml.scnn_dataset import collate_samples
from software.training.data import Batch
from software.training.dev_model import build_dev_model
from software.training.evaluate import CoarseMeter, make_meter, run_window

from .coarse_box_b import (BOX_ENCODINGS, LOG_SIZE_MAX, LOG_SIZE_MIN, check_encoding, encoding_fields,
                           resolve_box_encoding_cli)
from .coarse_graphs import build_graph_model
from .dataset import PublicDataset, derived_totals
from .decode import LAYOUT, decode_category, iou
from .encoders import EncodeError
from .render import letterbox_geometry
from .train_public import GRAPH, GRAPH_CHOICES, load_state, parse_max_box, resolve_graph

SWEEP = (0.3, 0.5, 0.6, 0.7, 0.8, 0.9, 0.95)


def _skip_name(row: dict) -> str:
    """Dataset name and a hash of the sample id: CCPD sample ids carry the plate characters."""
    return row["dataset"] + ":" + hashlib.sha256(row["sample_id"].encode()).hexdigest()[:12]


def _identity(data: PublicDataset, state: Path, task: str, graph: str | None = None) -> dict:
    return {"built": str(data.built_dir), "config_sha256": data.config_file_sha256,
            "config_pin_sha256": data.config_pin["sha256"], "target_options": data.target_options,
            "derived_by_builder": derived_totals(data.records),
            "records_sha256": data.config["records"]["sha256"], "splits_sha256": data.config["splits"]["sha256"],
            "membership_sha256": data.membership_sha256, "graph_id": resolve_graph(task, graph),
            "state": str(state), "state_sha256": hashlib.sha256(Path(state).read_bytes()).hexdigest()}


def _injected(weights: dict | None) -> dict:
    """Identity of an injected model (audit fix 07/11/2026): ``state``/``state_sha256`` above always name the FP32
    source state file; a caller that passes its own model (``quant_public.evaluate_int8``: the INT8 QAT model in float64,
    or the FP32 source) also passes ``weights`` saying what actually ran, and the report copies it."""
    return {} if weights is None else {"weights": dict(weights), "state_role": "source state of the injected model"}


BOX_SIZE_ERROR_UNITS = {"linear": "px", "log": "abs_delta_ln_x_stride"}


def _encoding_report(encoding: str, provenance: dict | None) -> dict:
    """``box_encoding`` of a coarse report and, when the caller resolved it (the command line always does), where it
    came from: ``box_encoding_source`` (record, argument or default_no_record) and ``box_encoding_record`` (audit fix
    07/11/2026). A provenance that names another encoding than the one measured is a caller error."""
    check_encoding(encoding)
    if provenance is None:
        return {"box_encoding": encoding}
    if provenance["box_encoding"] != encoding:
        raise ValueError(f"the provenance names box encoding {provenance['box_encoding']!r}, the measurement uses {encoding!r}")
    return encoding_fields(provenance)


class DecodedBoxMeter(CoarseMeter):
    """The frozen ``CoarseMeter`` plus the box size error in decoded letterboxed pixels (Direction B log weights).

    The frozen meter reports ``box_w_mae_px`` / ``box_h_mae_px`` as |prediction - target| x stride on the size
    channels; under the log encoding that is |delta ln(side / stride)| x stride, not pixels (audit fix 07/11/2026;
    ``software/training/evaluate.py`` stays as it is). Every frozen number is kept; on the same matched cells this adds
    the mean absolute error of the decoded sizes (``decode_size``: stride x exp of the clamped value) as
    ``box_w_mae_decoded_px`` and ``box_h_mae_decoded_px``."""

    def __init__(self, threshold: float) -> None:
        super().__init__(threshold)
        self.decoded = {name: [0.0, 0.0] for name in LAYOUT}

    def update(self, supervision, outputs) -> None:
        super().update(supervision, outputs)
        for name, (head, stride, objectness, width, height, _, _) in LAYOUT.items():
            prediction, target = outputs[head], supervision.dense[head]
            valid = target.valid[:, objectness]
            positive = valid & (target.values[:, objectness] >= 0.5)
            decided = torch.sigmoid(prediction[:, objectness]) >= self.threshold
            matched = decided & positive & target.valid[:, width] & target.valid[:, height]
            for slot, channel in enumerate((width, height)):
                guess = stride * torch.exp(prediction[:, channel].clamp(LOG_SIZE_MIN, LOG_SIZE_MAX))
                truth = stride * torch.exp(target.values[:, channel])
                self.decoded[name][slot] += float((guess - truth).abs()[matched].sum())

    def result(self) -> dict:
        report = super().result()
        for name, entity in report["entities"].items():
            matched = self.counts[name]["matched"]
            entity["box_w_mae_decoded_px"] = self.decoded[name][0] / matched if matched else None
            entity["box_h_mae_decoded_px"] = self.decoded[name][1] / matched if matched else None
        return report


def _label_box_units(metrics: dict, encoding: str | None) -> dict:
    """Name the unit of ``box_w_mae_px`` / ``box_h_mae_px`` next to the fields of a coarse metrics block (``encoding``
    None: another task, nothing to label). Audit fix 07/11/2026: under the log encoding they are not pixels."""
    if encoding is None:
        return metrics
    unit = BOX_SIZE_ERROR_UNITS[encoding]
    metrics["box_size_error_unit"] = unit
    for entity in metrics["entities"].values():
        entity["box_size_error_unit"] = unit
    return metrics


def _batch(task: str, items: list, device: str) -> Batch:
    images, supervision = collate_samples(items)
    return Batch(task, images, supervision, tuple(item.provenance["sample_id"] for item in items),
                 tuple("publisher" for _ in items), tuple("publisher" for _ in items),
                 items[0].sample.frame if task == "perception_coarse" else None,
                 torch.ones(len(items), dtype=torch.bool) if task == "plate_roi128x192" else None).to(device)


def measure(task: str, built: Path, state: Path, split: str, *, threshold: float = 0.5, batch_size: int = 8,
            limit: int | None = None, cache_dir: Path | None = None, device: str = "cpu",
            target_options: dict | None = None, graph: str | None = None, model: torch.nn.Module | None = None,
            weights: dict | None = None, box_encoding_provenance: dict | None = None) -> dict:
    """Project meters over the role (``limit``: deterministic hash subset, as the training loop's DEV subset);
    records that cannot be encoded are skipped and counted; metrics also per source dataset. A coarse report names the
    ``box_encoding`` of its targets (``target_options["coarse_box_encoding"]``, default linear) and the unit of the box
    size errors (``box_size_error_unit``); ``box_encoding_provenance`` (``coarse_box_b.resolve_box_encoding``) adds where
    the encoding came from."""
    graph_id = resolve_graph(task, graph)
    coarse_encoding = (target_options or {}).get("coarse_box_encoding", "linear") if task == "perception_coarse" else None
    encoding_keys = {} if coarse_encoding is None else {
        **_encoding_report(coarse_encoding, box_encoding_provenance), "box_size_error_unit": BOX_SIZE_ERROR_UNITS[coarse_encoding]}
    data = PublicDataset(built, task, split, cache_dir=cache_dir, max_items=limit, **(target_options or {}))
    if model is None:
        model = build_graph_model(graph_id)
        load_state(model, state)
    elif getattr(model, "graph_id", graph_id) != graph_id:
        raise ValueError("the model given belongs to another graph")
    model.eval().to(device)
    meters = defaultdict((lambda: DecodedBoxMeter(threshold)) if coarse_encoding == "log"
                         else (lambda: make_meter(task, threshold)))
    step = 1 if task == "perception_coarse" else batch_size
    datasets, skipped = Counter(), []
    with torch.no_grad():
        for start in range(0, len(data), step):
            items = []
            for i in range(start, min(start + step, len(data))):
                try:
                    items.append(data[i])
                except EncodeError as error:
                    skipped.append([_skip_name(data.records[i]), str(error)[:80]])
            by_dataset = defaultdict(list)
            for item in items:
                by_dataset[item.provenance["dataset"]].append(item)
            for name, group in by_dataset.items():
                batch = _batch(task, group, device)
                (outputs,) = run_window(model, task, [batch], bptt=False)
                meters["__all__"].update(batch.supervision, outputs)
                meters[name].update(batch.supervision, outputs)
                datasets[name] += len(group)
    return {"schema": "EITS_PUBLIC_EVALUATION_2", "task": task, "split": split, **_identity(data, state, task, graph),
            "subset": None if limit is None else {"rule": "first N by sha256('subset|'+sample_id)", "limit": limit},
            "n_items": sum(datasets.values()), "n_skipped": len(skipped), "skipped_examples": skipped[:5],
            "datasets": dict(datasets), "objectness_threshold": threshold,
            "metrics": _label_box_units(meters["__all__"].result(), coarse_encoding),
            "model_class": type(model).__name__, **_injected(weights),
            **encoding_keys,
            "metrics_by_dataset": {name: _label_box_units(meter.result(), coarse_encoding)
                                   for name, meter in meters.items() if name != "__all__"},
            "scope": "Public held-out measurement; not independent Vietnamese ground truth; closes no gate"}


def _ap(scored: list[tuple[float, bool]], n_gt: int) -> float | None:
    """All-point interpolated average precision (VOC style)."""
    if n_gt == 0:
        return None
    import numpy as np
    if not scored:
        return 0.0
    hits = np.array([hit for _, hit in sorted(scored, key=lambda item: -item[0])], dtype=np.float64)
    tp = np.cumsum(hits)
    precisions = tp / np.arange(1, len(hits) + 1)
    recalls = tp / n_gt
    envelope = np.maximum.accumulate(precisions[::-1])[::-1]       # best precision at this or any later rank
    return float(np.sum(np.diff(np.concatenate(([0.0], recalls))) * envelope))


def measure_coarse_objects(built: Path, state: Path, split: str, *, limit: int | None = None,
                           cache_dir: Path | None = None, device: str = "cpu", iou_min: float = 0.5,
                           floor: float = 0.05, max_box_px: dict | None = None, graph: str | None = None,
                           box_encoding: str = "linear", model: torch.nn.Module | None = None,
                           weights: dict | None = None, box_encoding_provenance: dict | None = None) -> dict:
    """Object-level detection quality of the coarse graph: peak/NMS boxes (``decode``) matched to the record boxes.
    ``box_encoding`` is how the size channels of the weights are encoded (the command line resolves it from the record
    next to the state); ``box_encoding_provenance`` (``coarse_box_b.resolve_box_encoding``) adds where it came from.

    Precision (and AP) is counted only where the record's coverage for the category is ``exhaustive``; recall on every
    record with boxes. Detections overlapping an ignore region or an ignored box (IoU >= 0.5 or centre inside) count
    neither way. Boxes smaller than 2 letterboxed pixels are ignored boxes, as in the targets, and so are boxes whose
    letterboxed long side exceeds ``max_box_px`` of their category (the objects a run trained with --coarse-max-box was
    told to ignore).
    """
    graph_id = resolve_graph("perception_coarse", graph)
    encoding_keys = _encoding_report(box_encoding, box_encoding_provenance)       # refuses a bad encoding before the work
    data = PublicDataset(built, "perception_coarse", split, cache_dir=cache_dir, max_items=limit)
    if model is None:
        model = build_graph_model(graph_id)
        load_state(model, state)
    elif getattr(model, "graph_id", graph_id) != graph_id:
        raise ValueError("the model given belongs to another graph")
    model.eval().to(device)
    results = {cat: defaultdict(lambda: {"scored": [], "n_gt": 0, "n_gt_all": 0, "recall_hits": Counter()})
               for cat in ("vehicle", "rider", "head")}
    motorcycle = Counter()
    skipped, evaluated = [], 0
    with torch.no_grad():
        for index in range(len(data)):
            row = data.records[index]
            try:
                item = data[index]
            except EncodeError as error:
                skipped.append([_skip_name(row), str(error)[:80]])
                continue
            evaluated += 1
            (outputs,) = run_window(model, "perception_coarse", [_batch("perception_coarse", [item], device)], bptt=False)
            width, height = row["image"]["width"], row["image"]["height"]
            rw, rh, left, top = letterbox_geometry(width, height)
            sx, sy = rw / width, rh / height
            lb = lambda b: [left + b[0] * sx, top + b[1] * sy, left + b[2] * sx, top + b[3] * sy]
            annotation = row["annotation"]
            ignore_boxes = [lb(b) for b in annotation.get("ignore_regions", ())]
            for cat in ("vehicle", "rider", "head"):
                gts, gt_subtypes = [], []
                for entity in annotation["entities"]:
                    if entity["category"] != cat:
                        continue
                    box = lb(entity["bbox"])
                    too_large = max_box_px is not None and max(box[2] - box[0], box[3] - box[1]) > max_box_px.get(cat, float("inf"))
                    if entity.get("ignore") or box[2] - box[0] < 2 or box[3] - box[1] < 2 or too_large:
                        ignore_boxes.append(box)
                    else:
                        gts.append(box)
                        gt_subtypes.append(entity.get("subtype"))
                observable = annotation["coverage"].get(cat) == "exhaustive"
                bucket = results[cat][row["dataset"]]
                bucket["n_gt_all"] += len(gts)
                if observable:
                    bucket["n_gt"] += len(gts)
                if not gts and not observable:
                    continue
                detections = decode_category(outputs, cat, threshold=floor, box_encoding=box_encoding)
                taken = set()
                for det in detections:
                    best, best_iou = None, iou_min
                    for k, gt in enumerate(gts):
                        overlap = iou(det["bbox"], gt)
                        if k not in taken and overlap >= best_iou:
                            best, best_iou = k, overlap
                    if best is not None:
                        taken.add(best)
                        for t in SWEEP:
                            if det["score"] >= t:
                                bucket["recall_hits"][t] += 1
                        if observable:
                            bucket["scored"].append((det["score"], True))
                        if cat == "vehicle" and gt_subtypes[best] in ("motorcycle", "car", "bus", "truck", "bicycle", "other"):
                            is_moto = gt_subtypes[best] == "motorcycle"
                            motorcycle["tp" if is_moto and det["motorcycle"] >= 0.5 else
                                       "fn" if is_moto else "fp" if det["motorcycle"] >= 0.5 else "tn"] += 1
                        continue
                    cx, cy = (det["bbox"][0] + det["bbox"][2]) / 2, (det["bbox"][1] + det["bbox"][3]) / 2
                    ignored = any(iou(det["bbox"], b) >= 0.5 or (b[0] <= cx <= b[2] and b[1] <= cy <= b[3])
                                  for b in ignore_boxes)
                    if observable and not ignored:
                        bucket["scored"].append((det["score"], False))
    report = {}
    for cat, by_dataset in results.items():
        merged = {"scored": [], "n_gt": 0, "n_gt_all": 0, "recall_hits": Counter()}
        per = {}
        for name, bucket in by_dataset.items():
            merged["scored"] += bucket["scored"]
            merged["n_gt"] += bucket["n_gt"]
            merged["n_gt_all"] += bucket["n_gt_all"]
            merged["recall_hits"].update(bucket["recall_hits"])
            per[name] = _summarise(bucket)
        report[cat] = {"all": _summarise(merged), "by_dataset": per}
    moto = motorcycle
    report["vehicle"]["motorcycle_flag_on_matched"] = {
        **dict(moto), "accuracy": (moto["tp"] + moto["tn"]) / max(1, sum(moto.values()))}
    return {"schema": "EITS_PUBLIC_OBJECT_EVALUATION_1", "task": "perception_coarse", "split": split,
            **_identity(data, state, "perception_coarse", graph), "iou_min": iou_min, "score_floor": floor,
            **encoding_keys, "model_class": type(model).__name__, **_injected(weights), "max_box_px_ignored": max_box_px,
            "subset": None if limit is None else {"rule": "first N by sha256('subset|'+sample_id)", "limit": limit},
            "n_items": evaluated, "n_skipped": len(skipped), "skipped_examples": skipped[:5], "objects": report,
            "scope": "Public held-out measurement; demo peak/NMS decoder, not the contract decoder; closes no gate"}


def measure_plate_e2e(built: Path, plate_state: Path, ocr_state: Path | None, split: str, *, limit: int | None = None,
                      device: str = "cpu", refine: bool = False, plate_model: torch.nn.Module | None = None,
                      ocr_model: torch.nn.Module | None = None, weights: dict | None = None) -> dict:
    """End-to-end plate reading as the demo does it: arg-max objectness cell -> its four corners -> (optional) rectified
    crop -> OCR greedy text, compared with the record's corners and the paired OCR record's text. The paired texts are
    loaded whenever an OCR model is used (``ocr_state`` or an injected ``ocr_model``); with no plate that has a paired
    text nothing was measured and the exact-match and character error rates are None, never 0.0 (audit fix 07/11/2026)."""
    import numpy as np
    from software.ml.losses import OCR_ALPHABET
    from software.training.evaluate import greedy_ctc_decode
    from .encoders import decode_rgb, encode_ocr_quad, encode_plate
    plates = PublicDataset(built, "plate_roi128x192", split, max_items=limit)
    texts = {}
    if ocr_state is not None or ocr_model is not None:
        for row in PublicDataset(built, "ocr_line32x160", split).records:
            texts[row["image"]["sha256"]] = (row["annotation"]["text"], row["annotation"].get("crop_left_fraction", 0.0))
    if plate_model is None:
        plate_model = build_dev_model(GRAPH["plate_roi128x192"])
        load_state(plate_model, plate_state)
    plate_model.eval().to(device)
    if ocr_model is None and ocr_state is not None:
        ocr_model = build_dev_model(GRAPH["ocr_line32x160"])
        load_state(ocr_model, ocr_state)
    if ocr_model is not None:
        ocr_model.eval().to(device)
    errors_lb, errors_src, peak_dist, e2e, edits, chars = [], [], Counter(), Counter(), 0, 0
    skipped, refined = [], 0
    with torch.no_grad():
        for row in plates.records:
            annotation = row["annotation"]
            try:
                pixels, _ = decode_rgb(plates._raw(row["image"]))
                tensor, _, geometry, supervision = encode_plate(pixels, annotation["roi"], annotation["plate_bbox"],
                                                               annotation["corners"], annotation.get("exhaustive", False),
                                                               corner_order=annotation.get("corner_order", "topmost_first"))
            except EncodeError as error:
                skipped.append([_skip_name(row), str(error)[:80]])
                continue
            head = plate_model(tensor[None].to(device)).outputs["corners"][0].float().cpu()
            heat = torch.sigmoid(head[0])
            row_i, col_i = divmod(int(torch.argmax(heat)), 24)
            target = supervision.dense["corners"]
            (true_r, true_c), = [(r, c) for r in range(16) for c in range(24) if float(target.values[0, 0, r, c]) == 1.0]
            peak_dist[max(abs(row_i - true_r), abs(col_i - true_c))] += 1
            x1, y1, x2, y2 = geometry["roi"]
            rw, rh = geometry["resized_wh"]
            left, top = geometry["pad_left_top"]
            predicted_lb = [(float(head[1 + 2 * k, row_i, col_i]) * 8 + 8 * col_i + 4,
                             float(head[2 + 2 * k, row_i, col_i]) * 8 + 8 * row_i + 4) for k in range(4)]
            truth_lb = [(float(target.values[0, 1 + 2 * k, true_r, true_c]) * 8 + 8 * true_c + 4,
                         float(target.values[0, 2 + 2 * k, true_r, true_c]) * 8 + 8 * true_r + 4) for k in range(4)]
            errors_lb.append(float(np.mean([np.hypot(a[0] - b[0], a[1] - b[1]) for a, b in zip(predicted_lb, truth_lb)])))
            quad = [[x1 + (ex - left) * (x2 - x1) / rw, y1 + (ey - top) * (y2 - y1) / rh] for ex, ey in predicted_lb]
            if refine:
                from .demo_video import plate_quad_in_roi, refine_roi
                roi2 = refine_roi(quad, pixels.shape[1], pixels.shape[0])
                if roi2 is not None:
                    quad2, _ = plate_quad_in_roi(pixels, roi2, plate_model, device)
                    if quad2 is not None:
                        quad = quad2
                        refined += 1
            errors_src.append(float(np.mean([np.hypot(a[0] - b[0], a[1] - b[1]) for a, b in zip(quad, annotation["corners"])])))
            if ocr_model is not None and row["image"]["sha256"] in texts:
                text, fraction = texts[row["image"]["sha256"]]
                e2e["ocr_attempted"] += 1
                try:
                    line, _, _, _ = encode_ocr_quad(pixels, quad, text, crop_left_fraction=fraction)
                except (EncodeError, np.linalg.LinAlgError):          # a degenerate predicted quad reads nothing
                    e2e["ocr_unreadable_quad"] += 1
                    edits += len(text)
                    chars += len(text)
                    continue
                logits = ocr_model(line[None].to(device)).outputs["ctc_logits_tnc"][:, 0].float().cpu()
                read = "".join(OCR_ALPHABET[i] for i in greedy_ctc_decode(logits))
                e2e["ocr_exact"] += int(read == text)
                edits += _levenshtein(read, text)
                chars += len(text)
            elif ocr_model is not None:
                e2e["ocr_plates_without_paired_text"] += 1
    n = len(errors_lb)
    q = lambda v, f: float(np.quantile(v, f)) if v else None
    return {"schema": "EITS_PUBLIC_PLATE_E2E_1", "split": split, **_identity(plates, plate_state, "plate_roi128x192"),
            "model_class": type(plate_model).__name__,
            "ocr_model_class": None if ocr_model is None else type(ocr_model).__name__, **_injected(weights),
            "ocr_state": None if ocr_state is None else {"path": str(ocr_state),
                                                        "sha256": hashlib.sha256(Path(ocr_state).read_bytes()).hexdigest()},
            "subset": None if limit is None else {"rule": "first N by sha256('subset|'+sample_id)", "limit": limit},
            "n_plates": n, "n_skipped": len(skipped), "skipped_examples": skipped[:5], "refine_second_pass": refine,
            "n_refined": refined,
            "argmax_cell_distance_to_true_cell": {str(k): v for k, v in sorted(peak_dist.items())},
            "argmax_corner_error_letterbox_px": {"mean": float(np.mean(errors_lb)) if n else None, "median": q(errors_lb, 0.5),
                                                 "p90": q(errors_lb, 0.9),
                                                 "share_le_4px": sum(e <= 4 for e in errors_lb) / n if n else None,
                                                 "share_le_8px": sum(e <= 8 for e in errors_lb) / n if n else None},
            "argmax_corner_error_source_px": {"mean": float(np.mean(errors_src)) if n else None, "median": q(errors_src, 0.5)},
            "end_to_end_ocr": None if ocr_model is None else {
                **dict(e2e), "ocr_attempted": e2e["ocr_attempted"], "ocr_exact": e2e["ocr_exact"],
                "exact_match_rate": e2e["ocr_exact"] / e2e["ocr_attempted"] if e2e["ocr_attempted"] else None,
                "character_error_rate": edits / chars if chars else None},
            "scope": "Public held-out measurement of the demo decoding path; closes no gate"}


def _levenshtein(a: str, b: str) -> int:
    previous = list(range(len(b) + 1))
    for i, ca in enumerate(a, 1):
        current = [i]
        for j, cb in enumerate(b, 1):
            current.append(min(previous[j] + 1, current[j - 1] + 1, previous[j - 1] + (ca != cb)))
        previous = current
    return previous[-1]


def _summarise(bucket: dict) -> dict:
    scored, n_gt, n_gt_all = bucket["scored"], bucket["n_gt"], bucket["n_gt_all"]
    sweep = {}
    for t in SWEEP:
        tp = sum(1 for score, hit in scored if hit and score >= t)
        fp = sum(1 for score, hit in scored if not hit and score >= t)
        precision = tp / (tp + fp) if tp + fp else None
        recall_exhaustive = tp / n_gt if n_gt else None
        f1 = (2 * precision * recall_exhaustive / (precision + recall_exhaustive)
              if precision and recall_exhaustive else (0.0 if n_gt else None))
        sweep[str(t)] = {"precision": precision, "recall": recall_exhaustive, "f1": f1,
                         "recall_all_records": bucket["recall_hits"][t] / n_gt_all if n_gt_all else None}
    return {"n_gt_exhaustive": n_gt, "n_gt_all": n_gt_all, "ap": _ap(scored, n_gt), "sweep": sweep}


def measure_rc3_dev(task: str, state: Path, device: str = "cpu") -> dict:
    """The project's same-source rc3 dev (helmet 360 / OCR 185 rows) through the accepted ``evaluate()``."""
    from software.ml.scnn_dataset import ScnnDataset
    from software.training.data import TrainingSource
    from software.training.evaluate import evaluate
    from .train_public import RC3_CONFIG, RC3_CONFIG_SHA256, REPO
    data = ScnnDataset(REPO, RC3_CONFIG, RC3_CONFIG_SHA256, graph_id=task, split="internal_validation")
    model = build_dev_model(GRAPH[task])
    load_state(model, state)
    model.to(device)
    report = evaluate(model, TrainingSource(data, task=task, split="dev"), "dev")
    report["state"] = str(state)
    report["state_sha256"] = hashlib.sha256(Path(state).read_bytes()).hexdigest()
    report["scope"] = "rc3 dev: same-source sanity set (F-08), not independent"
    return report


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--task", required=True, choices=sorted(GRAPH))
    parser.add_argument("--rc3-dev", action="store_true", help="measure the project's rc3 dev instead of a built dir")
    parser.add_argument("--built", type=Path)
    parser.add_argument("--state", type=Path, required=True)
    parser.add_argument("--graph", choices=GRAPH_CHOICES,
                        help="dev graph of the weights (default: the task's v1 graph); "
                             "the other coarse graphs (v2, a90, a95) for --task perception_coarse only")
    parser.add_argument("--split", default="public_test", choices=("public_test", "internal_validation", "internal_train"),
                        help="internal_train only for fit diagnostics (how well the model fits data it trained on)")
    parser.add_argument("--threshold", type=float, default=0.5)
    parser.add_argument("--limit", type=int)
    parser.add_argument("--cache-dir", type=Path)
    parser.add_argument("--device", default="cpu")
    parser.add_argument("--objects", action="store_true", help="coarse: object-level P/R/AP instead of the cell meter")
    parser.add_argument("--e2e-ocr", type=Path, help="plate: end-to-end arg-max decoding, reading with this OCR state")
    parser.add_argument("--e2e", action="store_true", help="plate: end-to-end arg-max decoding without OCR")
    parser.add_argument("--refine", action="store_true", help="plate e2e: second pass on a tight ROI around pass 1")
    parser.add_argument("--iou", type=float, default=0.5, help="coarse --objects: IoU needed for a match")
    parser.add_argument("--coarse-positive-cells", choices=("centre", "central"), default="centre",
                        help="cell meter targets, as the run's option")
    parser.add_argument("--coarse-central-radius", type=int, help="cell meter targets, as the run's option")
    parser.add_argument("--coarse-max-box", help="as the run's option; also turns larger GT boxes into ignore boxes in --objects")
    parser.add_argument("--plate-regression-cells", choices=("centre", "inside"), default="centre",
                        help="cell meter targets, as the run's option")
    parser.add_argument("--box-encoding", choices=BOX_ENCODINGS, default=None,
                        help="coarse size channels of the weights: linear or Direction B/C log (default: the encoding "
                             "recorded next to --state, else linear with a warning); a value that contradicts the "
                             "record is refused")
    parser.add_argument("--out", type=Path)
    args = parser.parse_args()
    if args.out is not None and args.out.exists():
        parser.error("--out exists; reports are never overwritten")
    if args.out is not None and not args.out.parent.is_dir():
        parser.error("the directory of --out does not exist")
    try:
        max_box = parse_max_box(args.coarse_max_box)
        graph_id = resolve_graph(args.task, args.graph)
    except ValueError as error:
        parser.error(str(error))
    if args.rc3_dev and graph_id != GRAPH[args.task]:
        parser.error("--rc3-dev measures the task's v1 graph only; drop --graph")
    if args.coarse_central_radius is not None and args.coarse_central_radius < 0:
        parser.error("--coarse-central-radius must be >= 0")
    target_options = {"plate_regression_cells": args.plate_regression_cells,
                      "coarse_positive_cells": args.coarse_positive_cells,
                      "coarse_central_radius": args.coarse_central_radius, "coarse_max_box_px": max_box}
    if args.box_encoding not in (None, "linear") and args.task != "perception_coarse":
        parser.error("--box-encoding is for --task perception_coarse")
    box_encoding, box_provenance = "linear", None
    if args.task == "perception_coarse" and not args.rc3_dev:
        box_encoding, box_provenance = resolve_box_encoding_cli(args.state, args.box_encoding, error=parser.error)
        if box_encoding != "linear":
            target_options["coarse_box_encoding"] = box_encoding
    if args.rc3_dev:
        report = measure_rc3_dev(args.task, args.state, args.device)
    else:
        if args.built is None:
            parser.error("--built is required unless --rc3-dev")
        if args.task == "plate_roi128x192" and (args.e2e or args.e2e_ocr):
            report = measure_plate_e2e(args.built, args.state, args.e2e_ocr, args.split, limit=args.limit,
                                       device=args.device, refine=args.refine)
        elif args.objects:
            if args.task != "perception_coarse":
                parser.error("--objects is for perception_coarse")
            report = measure_coarse_objects(args.built, args.state, args.split, limit=args.limit,
                                            cache_dir=args.cache_dir, device=args.device, iou_min=args.iou,
                                            max_box_px=max_box, graph=args.graph, box_encoding=box_encoding,
                                            box_encoding_provenance=box_provenance)
        else:
            report = measure(args.task, args.built, args.state, args.split, threshold=args.threshold,
                             limit=args.limit, cache_dir=args.cache_dir, device=args.device,
                             target_options=target_options, graph=args.graph, box_encoding_provenance=box_provenance)
    text = json.dumps(report, indent=1, sort_keys=True, default=str)
    print(text)
    if args.out is not None:
        args.out.write_text(text + "\n")


if __name__ == "__main__":
    main()
