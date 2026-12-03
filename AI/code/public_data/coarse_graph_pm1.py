r"""FPGA-budgeted Direction A coarse graphs ``perception_coarse_dev_a90`` and ``perception_coarse_dev_a95`` (05/11/2026).

Why: the Direction A graph v2 (``coarse_graph_v2``) costs 2,334,369 PM1 slots per coarse job, so the Stress69 load of
docs/Specification.md A7.3 (30 coarse + 1024 helmet + 96 plate + 192 OCR-row jobs per second at 100 MHz) reaches 129.1 %
(v1: 1,689,147 slots, 109.7 %, already NO_GO). These two graphs keep the Direction A topology (stride-32 context stage,
top-down fusion) with narrower widths, multiples of the 12 PE lanes in the high-resolution stages (12/24/48/96; the A90
P4 path at 32 and the A95 stride-32 stage at 128 are not), picked by a fixed rule from a 220,320-variant HOST grid (A90
only after the rule relaxed the vehicle-head input from 48 to 24 channels; report and independent verification:
~/Documents/EITS-train-public-20261101/coarse_v2_20261103/variants_fpga_20261105/; the owner approved training both on
05/11/2026):

* ``perception_coarse_dev_a90``: PM1 floor 1,021,920 slots per job, Stress69 89.7 % (the accumulated helmet burst fits
  only with the trained dev helmet graph: 97.7 %); 97,725 parameters; vehicle-head receptive field 287-319 px;
* ``perception_coarse_dev_a95``: 1,192,392 slots, Stress69 94.8 % (the accumulated helmet burst does not fit with either
  helmet graph: 102.8 % / 108.9 %); 185,349 parameters; receptive field 319-351 px.

Both keep the v1 input, the v1 heads (``vehicle_head`` 8x48x80, ``rider_head`` 13x96x160, raw S32), the single v1
``recurrent_lif`` [64,24,40] (``p4_current`` 64 channels) and only operators of ``software.ml.graphs.ALLOWED_OPS``
(stem 3x3/s2, DW 3x3 s1/s2, pointwise 1x1, spike 1x1, ADD, nearest 2x). They are a NEW development identity in a NEW
pinned bundle (``configs/dev/scnn_graphs_coarse_pm1.json``, ``DEV_GRAPH_PM1_DIGESTS`` / ``load_dev_graph_tables_pm1`` in
``software.ml.dev_graphs``); v1 and v2 stay byte for byte. Like v2 they have no numeric package yet.

Topology (``CONFIGS``): stem -> DW s2 -> 1x1 (stride 4) -> DW s2 -> 1x1 (stride 8) -> DW s2 -> 1x1 (stride 16, the trunk;
no stride-16 residual block) -> P4 hybrid branch on the trunk (dense projection, ``p4_current``, the LIF, spike projection,
ADD) and a stride-32 stage (DW s2, 1x1, ``n32`` DW-1x1-1x1 residual blocks) -> 1x1 + nearest 2x + ADD into the P4 fuse
[-> DW+1x1 refine] -> stride-8 neck (1x1 + nearest 2x + ADD with a lateral of the stride-8 trunk, DW+1x1) ->
``vehicle_head``; the stride-4 rider path (lateral of the stride-4 trunk + upsampled neck, DW+1x1 refine) ->
``rider_head``. The widths below are the whole difference between the two graphs.

``pm1_slot_floor`` is the PM1 recount: S = B + F_R1 + 7C + padded_weight_bytes/32 + 6Q + (17C + Q) + 2*ADD_pairs +
16*ADD_sessions + 13*LIF_vectors (policy PM1_R204_BASE12_R1_BULK_C7_LIF13_CTRL17CQ of the archived Research.md table,
data/backups/20261018_docsync7/Research.md.before_docsync7; the A7.3 prose "ADD (7 slot/session)" does not reproduce that
table). It reproduces the published per-job costs of the frozen research graphs (tests). S is the floor of that
conditional policy, not a qualified job bound: nearest upsample, DDR traffic, CPU and backpressure are not in it, and the
ADD term is defined in the repository only for the frozen 32-channel ADD on 8x8/8x16 tiles (scripts/audit_service_budget.py),
so for other ADD widths and for the edge tiles of the 12x20 stride-32 maps the per-12-lane-group rule is an extrapolation
(A90: 94,656 of its 107,040 ADD slots, 9.3 % of S; A95: all 122,048, 10.2 %). Hardware is parked: all of it is HOST
arithmetic.

    .venv/bin/python -B -m software.public_data.coarse_graph_pm1 --check          # bundle on disk == generator
    .venv/bin/python -B -m software.public_data.coarse_graph_pm1 --write          # first generation (never overwrites)
    .venv/bin/python -B -m software.public_data.coarse_graph_pm1 --summary        # numbers of both graphs
"""
from __future__ import annotations

import argparse
import contextlib
import copy
import json
import math
import sys
from typing import TYPE_CHECKING, Any, Mapping

import torch

from software.ml.dev_graphs import (DEFAULT_DEV_GRAPH_PATH, DEV_GRAPH_BUNDLE_SCHEMA, DEV_GRAPH_BUNDLE_SHA256,
                                    DEV_GRAPH_DIGESTS, DEV_GRAPH_PM1_PATH, DEV_GRAPH_SCHEMA, ROOT,
                                    load_dev_graph_tables, load_dev_graph_tables_pm1)

from . import coarse_graph_v2 as c2

if TYPE_CHECKING:
    from software.training.dev_model import DevGraphModel

GRAPH_A90 = "perception_coarse_dev_a90"
GRAPH_A95 = "perception_coarse_dev_a95"
GRAPH_IDS = (GRAPH_A90, GRAPH_A95)
BASE_GRAPH_ID = c2.BASE_GRAPH_ID
TASK = c2.TASK
RELEASE_ID = "SCNN_COARSE_DIRECTION_A_PM1_DEV_1"
BUNDLE_PATH = DEV_GRAPH_PM1_PATH
# Widths (channels) and depths. stem/s2/s3/s4: outputs of the stem and of the 1x1 after each DW s2 (strides 2/4/8/16);
# n16: single-1x1 residual blocks at stride 16; s5/n32: stride-32 stage width and DW-1x1-1x1 residual blocks; p4: P4
# dense/spike projections, merge (and refine) width; p4_refine: DW+1x1 after the stride-32 merge; p3: stride-8 lateral,
# ADD and DW width; p3_out: p3_refine_pw output (input of vehicle_head and p3_to_p2); p2: stride-4 rider path width;
# p2_refine: DW+1x1 before rider_head.
CONFIGS: dict[str, dict[str, Any]] = {
    GRAPH_A90: {"stem": 12, "s2": 24, "s3": 48, "s4": 96, "n16": 0, "s5": 96, "n32": 3, "p4": 32, "p4_refine": True,
                "p3": 24, "p3_out": 24, "p2": 24, "p2_refine": True},
    GRAPH_A95: {"stem": 12, "s2": 24, "s3": 48, "s4": 96, "n16": 0, "s5": 128, "n32": 4, "p4": 48, "p4_refine": False,
                "p3": 24, "p3_out": 48, "p2": 24, "p2_refine": True},
}
BUDGET_TIER = {GRAPH_A90: "90 %", GRAPH_A95: "95 %"}      # Stress69 load ceiling the graph was picked under


# ----------------------------------------------------------------------------------------------------------------
# graph generator
# ----------------------------------------------------------------------------------------------------------------
def _topology_note(graph_id: str, cfg: Mapping[str, Any]) -> str:
    return (f"Direction A with a PM1 budget (graph picked under {BUDGET_TIER[graph_id]} of the Stress69 load, 05/11/2026) "
            f"on perception_coarse_dev_v1: stem {cfg['stem']}, stride-4 trunk {cfg['s2']}, stride-8 trunk {cfg['s3']}, "
            f"stride-16 trunk {cfg['s4']} with {cfg['n16']} residual blocks, P4 dense/spike projections {cfg['p4']} "
            f"channels (the single LIF [64,24,40] is unchanged), stride-32 stage {cfg['s5']} channels with {cfg['n32']} "
            f"DW-1x1-1x1 residual blocks, top-down 1x1 + nearest2x + add_requant_align fusion s32->s16->s8"
            f"{' with a DW+1x1 refine after the s32 merge' if cfg['p4_refine'] else ''}, stride-8 neck "
            f"{cfg['p3']}->{cfg['p3_out']}, stride-4 rider path {cfg['p2']}"
            f"{' with its DW+1x1 refine' if cfg['p2_refine'] else ''}; head names and head shapes unchanged")


def build_pm1_graph(graph_id: str) -> dict[str, Any]:
    """The graph dict of ``graph_id`` (deterministic; no file is written)."""
    if graph_id not in CONFIGS:
        raise ValueError(f"unknown PM1 graph {graph_id!r}; known: {GRAPH_IDS}")
    cfg = CONFIGS[graph_id]
    base = load_dev_graph_tables()[BASE_GRAPH_ID]
    lif = next(node for node in base["layers"] if node["op"] == "recurrent_lif")
    b = c2.GraphBuilder(base["input"]["shape_chw"])
    b.conv("stem", "input", cfg["stem"], kernel=3, stride=2)
    b.depthwise("s2_dw", "stem", stride=2)
    b.conv("s2_pw", "s2_dw", cfg["s2"])
    b.depthwise("s3_dw", "s2_pw", stride=2)
    b.conv("s3_pw", "s3_dw", cfg["s3"])
    b.depthwise("s4_dw", "s3_pw", stride=2)
    trunk = b.conv("s4_pw", "s4_dw", cfg["s4"])
    for k in range(cfg["n16"]):
        trunk = b.residual_block("s4_context" if k == 0 else f"s4_b{k}", trunk, separable_pair=False)
    # P4 hybrid branch on the stride-16 trunk; the LIF keeps its 64-channel input and its state
    b.conv("p4_dense_proj", trunk, cfg["p4"])
    b.conv("p4_current", trunk, 64, activation="none")
    b.adopt(lif)
    b.conv("p4_spike_proj", "p4_lif", cfg["p4"], op="conv2d_spike_accumulate", activation="none")
    p4 = b.add("p4_temporal_fuse", "p4_dense_proj", "p4_spike_proj")
    # stride-32 stage and its top-down merge into the P4 fuse
    b.depthwise("s5_dw", trunk, stride=2)
    deep = b.conv("s5_pw", "s5_dw", cfg["s5"])
    for k in range(1, cfg["n32"] + 1):
        deep = b.residual_block(f"s5_b{k}", deep, separable_pair=True)
    b.conv("p5_lateral", deep, cfg["p4"], activation="none")
    b.upsample2x("p5_up", "p5_lateral")
    p4 = b.add("p4_merge", p4, "p5_up")
    if cfg["p4_refine"]:
        b.depthwise("p4_refine_dw", p4)
        p4 = b.conv("p4_refine_pw", "p4_refine_dw", cfg["p4"])
    if cfg["p4"] != cfg["p3"]:
        p4 = b.conv("p4_to_p3", p4, cfg["p3"], activation="none")
    # stride-8 neck and vehicle head
    b.upsample2x("p4_up", p4)
    b.conv("p3_lateral", "s3_pw", cfg["p3"])
    b.add("p3_add", "p3_lateral", "p4_up")
    b.depthwise("p3_refine_dw", "p3_add")
    b.conv("p3_refine_pw", "p3_refine_dw", cfg["p3_out"])
    b.conv("vehicle_head", "p3_refine_pw", 8, activation="none", raw=True)
    # stride-4 rider path
    b.conv("p2_lateral", "s2_pw", cfg["p2"])
    b.conv("p3_to_p2", "p3_refine_pw", cfg["p2"])
    b.upsample2x("p3_up", "p3_to_p2")
    rider = b.add("p2_add", "p2_lateral", "p3_up")
    if cfg["p2_refine"]:
        b.depthwise("p2_refine_dw", rider)
        rider = b.conv("p2_refine_pw", "p2_refine_dw", cfg["p2"])
    b.conv("rider_head", rider, 13, activation="none", raw=True)
    return {"schema": DEV_GRAPH_SCHEMA, "version": 3, "id": graph_id, "semantic_task_id": base["semantic_task_id"],
            "scope": base["scope"], "source_graph_bundle": copy.deepcopy(base["source_graph_bundle"]),
            "input": copy.deepcopy(base["input"]), "layers": b.layers, "outputs": copy.deepcopy(base["outputs"]),
            "state_only": copy.deepcopy(base["state_only"]),
            "derived_from": {"id": BASE_GRAPH_ID, "graph_sha256": DEV_GRAPH_DIGESTS[BASE_GRAPH_ID],
                             "bundle": {"path": str(DEFAULT_DEV_GRAPH_PATH.relative_to(ROOT)),
                                        "sha256": DEV_GRAPH_BUNDLE_SHA256}},
            "topology_change": _topology_note(graph_id, cfg)}


def build_pm1_bundle() -> dict[str, Any]:
    graphs = [build_pm1_graph(graph_id) for graph_id in GRAPH_IDS]
    return {"schema": DEV_GRAPH_BUNDLE_SCHEMA, "version": 3, "release_id": RELEASE_ID, "scope": graphs[0]["scope"],
            "training_authorized": False, "hardware_execution_authorized": False, "graphs": graphs}


def expected_bundle_bytes() -> bytes:
    return c2.render_bundle(build_pm1_bundle())


# ----------------------------------------------------------------------------------------------------------------
# PM1 recount (pure Python over a graph dict; research and dev graphs alike)
# ----------------------------------------------------------------------------------------------------------------
PE, SIMD, TILE_H, TILE_W = 12, 16, 8, 16
CLOCK_SLOTS_PER_SECOND = 100_000_000          # 100 MHz, one slot per clock
# Stress69 of docs/Specification.md A7.3: per second 30 coarse jobs plus these helmet/plate/OCR-row jobs at their
# published PM1 costs (the research graphs of configs/research_graphs.json)
STRESS69_OTHER_JOBS = {"helmet": (1024, 35_697), "plate": (96, 107_558), "ocr_row": (192, 63_419)}
STRESS69_COARSE_JOBS = 30
STRESS69_OTHERS = sum(count * slots for count, slots in STRESS69_OTHER_JOBS.values())          # 59,055,744 slots/s
_CONV_OPS = ("conv2d", "conv2d_spike_accumulate")


def _ceil(a: int, b: int) -> int:
    return -(-a // b)


def output_tiles(h: int, w: int) -> list[tuple[int, int]]:
    """Output tiles of a layer: software/ml/schedule.py::_spatial_tiles (min(8,H) x min(16,W), edge remainders)."""
    th, tw = min(TILE_H, h), min(TILE_W, w)
    return [(min(th, h - y), min(tw, w - x)) for y in range(0, h, th) for x in range(0, w, tw)]


def _conv_kind(layer: Mapping[str, Any]) -> str:
    cin, cout = layer["input_shape_chw"][0], layer["output_shape_chw"][0]
    (kh, kw), (sh, sw), groups = layer["kernel_hw"], layer["stride_hw"], layer["groups"]
    if groups == cin == cout and groups != 1 and (kh, kw) == (3, 3) and sh in (1, 2) and sw in (1, 2):
        return "dw3x3"
    if groups == 1 and (kh, kw) == (1, 1) and (sh, sw) == (1, 1):
        return "pointwise"
    if groups == 1 and cin <= 3 and (kh, kw) == (3, 3) and (sh, sw) == (2, 2):
        return "stem"
    if groups == 1 and cin == 128 and (kh, kw) == (1, 5) and (sh, sw) == (1, 1):
        return "ocr1x5"
    raise ValueError(f"{layer['output']}: no PM1 formatter for this geometry")


def _formatter_slots(kind: str, layer: Mapping[str, Any], oh: int, ow: int, kblocks: int, r1_stem: bool) -> int:
    """Formatter overhead of one context (software/ml/physical_schedule.py::_tile_counts and _r1_stem_tile)."""
    if kind == "pointwise":
        return 2
    if kind == "ocr1x5":
        return 4
    (kh, kw), (sh, sw) = layer["kernel_hw"], layer["stride_hw"]
    ww = _ceil((ow - 1) * sw + kw, 2)          # source patch width including the zero halo, in 2-byte words
    if kind == "dw3x3":
        return ww + (oh - 1) * _ceil(ww, 2) + 2 * oh
    # stem: R1 only on the 8x16 tile with a 17x33 patch (Ww 17) and Cin 1 or 3, else the R0 count
    r1_shape = (oh, ow, (oh - 1) * sh + kh, (ow - 1) * sw + kw, ww) == (8, 16, 17, 33, 17)
    if r1_stem and r1_shape and layer["input_shape_chw"][0] in (1, 3):
        return _ceil(3 * ww, 2) + 2 + (oh - 1) * max(0, ww + 2 - ow * kblocks)
    return _ceil(3 * ww, 2) + (oh - 1) * ww + 2 * oh


def pm1_slot_floor(graph: Mapping[str, Any], *, r1_stem: bool = True) -> dict[str, Any]:
    """PM1 slots of one job of ``graph``: ``S``, the named terms, the counts behind them, ``by_stride`` and per layer.

    Per convolution (dense with groups 1, or depthwise): K = (Cin/groups)*Kh*Kw, G = ceil(Cout/12),
    B = G*H*W*ceil(K/16), C = G*tiles (contexts), Q = C for a requantised output (0 for a raw head), padded weight bytes
    G*12*ceil(K/16)*16; per add_requant_align (Cout channels) ADD_pairs = ceil(Cout/12)*H*W and ADD_sessions =
    ceil(Cout/12)*tiles; per recurrent_lif LIF_vectors = ceil(Cout/12)*H*W. Nearest upsample and fixed means cost 0 here
    (not in S); their element counts are returned so a reader can price them separately."""
    input_h = graph["input"]["shape_chw"][1]
    counts = dict.fromkeys(("B", "F_R1", "C", "Q", "BULK256", "ADD_pairs", "ADD_sessions", "LIF_vectors",
                            "padded_weight_bytes", "upsample_output_elements", "mean_reduction_elements"), 0)
    rows = []
    for layer in graph["layers"]:
        op = layer["op"]
        c, h, w = layer["output_shape_chw"]
        tiles = output_tiles(h, w)
        row: dict[str, Any] = {"id": layer["output"], "op": op, "stride": input_h // h, "slots": 0}
        if op in _CONV_OPS:
            kind = _conv_kind(layer)
            cin, (kh, kw), groups = layer["input_shape_chw"][0], layer["kernel_hw"], layer["groups"]
            kblocks = _ceil(cin // groups * kh * kw, SIMD)
            g = _ceil(c, PE) if kind == "dw3x3" else groups * _ceil(c // groups, PE)
            contexts = g * len(tiles)
            values = {"B": g * h * w * kblocks,
                      "F_R1": g * sum(_formatter_slots(kind, layer, oh, ow, kblocks, r1_stem) for oh, ow in tiles),
                      "C": contexts, "Q": contexts if layer["requant"] else 0,
                      "padded_weight_bytes": g * PE * kblocks * SIMD}
            values["BULK256"] = values["padded_weight_bytes"] // 32
            row.update(kind=kind, G=g, kblocks=kblocks, **values,
                       slots=(values["B"] + values["F_R1"] + 24 * contexts + values["BULK256"] + 7 * values["Q"]))
            for key, value in values.items():
                counts[key] += value
        elif op == "add_requant_align":
            g = _ceil(c, PE)
            pairs, sessions = g * h * w, g * len(tiles)
            row.update(ADD_pairs=pairs, ADD_sessions=sessions, slots=2 * pairs + 16 * sessions)
            counts["ADD_pairs"] += pairs
            counts["ADD_sessions"] += sessions
        elif op == "recurrent_lif":
            vectors = _ceil(c, PE) * h * w
            row.update(LIF_vectors=vectors, slots=13 * vectors)
            counts["LIF_vectors"] += vectors
        elif op == "nearest_upsample2x":
            counts["upsample_output_elements"] += c * h * w
        elif op in ("mean_fixed_6x6", "height_mean_fixed2"):
            counts["mean_reduction_elements"] += c * h * w * (36 if op == "mean_fixed_6x6" else 2)
        else:
            raise ValueError(f"{layer['output']}: operator {op} is not in the PM1 recount")
        rows.append(row)
    terms = {"B": counts["B"], "F_R1": counts["F_R1"], "7C": 7 * counts["C"], "BULK256": counts["BULK256"],
             "6Q": 6 * counts["Q"], "17C+Q": 17 * counts["C"] + counts["Q"],
             "C7_warm": 2 * counts["ADD_pairs"] + 16 * counts["ADD_sessions"], "LIF13": 13 * counts["LIF_vectors"]}
    total = sum(terms.values())
    if total != sum(row["slots"] for row in rows):
        raise AssertionError("PM1 terms and per-layer slots disagree")
    by_stride: dict[int, int] = {}
    for row in rows:
        by_stride[row["stride"]] = by_stride.get(row["stride"], 0) + row["slots"]
    return {"S": total, "terms": terms, "counts": counts, "by_stride": dict(sorted(by_stride.items())), "layers": rows}


def stress69_load(coarse_slots: int, others: int = STRESS69_OTHERS) -> float:
    """Stress69 slots per second over the 100 MHz ceiling, with 30 jobs of a coarse graph costing ``coarse_slots``."""
    return (others + STRESS69_COARSE_JOBS * coarse_slots) / CLOCK_SLOTS_PER_SECOND


def stress69_coarse_budget(load: float = 1.0, others: int = STRESS69_OTHERS) -> int:
    """Largest coarse job cost (slots) keeping Stress69 at or below ``load`` of the ceiling."""
    return math.floor((load * CLOCK_SLOTS_PER_SECOND - others) / STRESS69_COARSE_JOBS)


# ----------------------------------------------------------------------------------------------------------------
# model builder
# ----------------------------------------------------------------------------------------------------------------
def load_graph_pm1(graph_id: str) -> dict[str, Any]:
    """A pinned PM1 graph (admitted through the PM1 registry of ``software.ml.dev_graphs``)."""
    if graph_id not in GRAPH_IDS:
        raise ValueError(f"unknown PM1 graph {graph_id!r}; known: {GRAPH_IDS}")
    return load_dev_graph_tables_pm1()[graph_id]


def build_pm1_model(graph_id: str, *, for_training: bool = False, seed: int | None = None,
                    residual_scale: float = c2.RESIDUAL_INIT_SCALE) -> DevGraphModel:
    """A plain ``DevGraphModel`` of a pinned PM1 graph, built exactly like ``coarse_graph_v2.build_coarse_v2_model``:
    ``for_training`` scales the residual-branch 1x1 convs (``c2.apply_residual_init``); ``seed`` seeds the CPU generator
    for the initial weights and restores its state afterwards."""
    from software.training.dev_model import DevGraphModel
    graph = load_graph_pm1(graph_id)
    context = contextlib.nullcontext()
    if seed is not None:
        context = torch.random.fork_rng(devices=[])
    with context:
        if seed is not None:
            torch.default_generator.manual_seed(seed)      # CPU generator only (torch.manual_seed would seed MPS too)
        model = DevGraphModel(graph)
        if for_training:
            c2.apply_residual_init(model, residual_scale)
    return model


def summary(graph: Mapping[str, Any]) -> dict[str, Any]:
    """The numbers recorded in the reports for one graph (``coarse_graph_v2.summary`` plus its PM1 cost)."""
    record = c2.summary(graph)
    pm1 = pm1_slot_floor(graph)
    record.update(pm1_slots_per_job=pm1["S"], pm1_terms=pm1["terms"], pm1_slots_by_stride=pm1["by_stride"],
                  stress69_load=round(stress69_load(pm1["S"]), 6),
                  not_in_pm1_floor={"nearest_upsample_output_elements": pm1["counts"]["upsample_output_elements"]})
    return record


# ----------------------------------------------------------------------------------------------------------------
# command line
# ----------------------------------------------------------------------------------------------------------------
def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    action = parser.add_mutually_exclusive_group(required=True)
    action.add_argument("--check", action="store_true", help="exit 1 unless the bundle file equals the generator output")
    action.add_argument("--write", action="store_true", help="write the bundle if it does not exist (never overwrites)")
    action.add_argument("--summary", action="store_true", help="print the numbers of both generated graphs")
    args = parser.parse_args(argv)
    if args.summary:
        print(json.dumps({graph_id: summary(build_pm1_graph(graph_id)) for graph_id in GRAPH_IDS}, indent=1, sort_keys=True))
        return 0
    wanted = expected_bundle_bytes()
    if args.write:
        if BUNDLE_PATH.exists():
            print(f"{BUNDLE_PATH} exists; nothing written", file=sys.stderr)
            return 0 if BUNDLE_PATH.read_bytes() == wanted else 1
        BUNDLE_PATH.write_bytes(wanted)
        print(f"wrote {BUNDLE_PATH} ({len(wanted)} bytes)")
        return 0
    same = BUNDLE_PATH.exists() and BUNDLE_PATH.read_bytes() == wanted
    print("bundle matches the generator" if same else "bundle differs from the generator or is missing")
    return 0 if same else 1


if __name__ == "__main__":
    sys.exit(main())
