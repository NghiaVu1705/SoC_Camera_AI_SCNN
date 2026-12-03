r"""Train one dev graph on public records, optionally together with the project's rc3 adapter (helmet/OCR).

Runs through ``software.training.loop.Trainer`` unchanged, so every real-data gate applies: the pilot config must hold
``training_authorized: true`` and caps >= ``--max-steps`` during the run (opened and closed by the caller's gate
script), ``max_seconds`` <= 1800 per run, DEV evaluation at least every 16 steps, FP32 DevGraphModel only, the pilot
batch budget. ``--print-pins`` prints the split/records pins of the selected data without training, so the gate
script can bind the run to exactly this data. ``--data rc3`` needs the project's local rc3 adapter
(``RC3_CONFIG``, an untracked work-item directory); a fresh checkout without it can use ``public:<built>`` only.

A ``--resume`` continues in the run directory of its checkpoint (``--out`` must be that directory) and writes its
summary and best weights under new names, so the first segment's files are kept.

``--graph perception_coarse_dev_v2`` trains the Direction A coarse graph (``coarse_graph_v2``) instead of the task's
default v1 graph, ``--graph perception_coarse_dev_a90`` / ``perception_coarse_dev_a95`` one of the PM1-budgeted Direction A
graphs (``coarse_graph_pm1``; every coarse graph id is in ``coarse_graphs.COARSE_GRAPH_IDS``); from scratch their residual
branches start near identity. ``--init-partial`` warm-starts only the tensors whose name and shape match the graph (for
example v1 coarse weights into v2) and records what was loaded. ``--data-order-seed`` replaces the pilot config's
``data_order_seed`` (order and photometric augmentation of the train role): every fresh run starts at epoch 0, so the
runs of a chain need distinct values or each revisits the same first part of the epoch (TASKS Q9); the value is in the
summary's ``config``. A value other than the pilot default also salts the dataset's per-access draws (negative subsets,
flips, jitters; ``run_draw_salt``), so a frame met again in a later run gets fresh negatives. Without these options a
run trains exactly as before.

Direction B (``coarse_box_b``, owner request 07/11/2026): ``--coarse-box-encoding log`` writes the coarse size channels
as ln(side / stride) (train and DEV targets), ``--coarse-loss ciou|giou`` replaces the smooth-L1 box loss of the four box
channels by 1 - CIoU / 1 - GIoU (``--iou-weight``, optional smooth L1 ``--box-l1-weight``); the loss object is installed
on the frozen Trainer after its gates ran, so every gate applies unchanged. ``--reset-box-channels`` (with ``--init``)
zeroes the size rows of both heads of a linear-encoding state before a log-encoding run. The defaults (linear,
partial) keep every earlier run, pin and loss exactly as before.

Audit fixes of 07/11/2026 for Direction B runs (any option above other than its default): (1) the loss kind, the IoU and
L1 weights and the reset are folded into the Trainer's resume hash (``direction_b_identity``), which every checkpoint
stores, and written to ``direction_b_options.json`` in the run directory when the run starts; a ``--resume`` that
changes one of them is refused with its name (a run directory without the record can only be resumed without Direction B
options). (2) The frozen DEV meter reports ``box_w_mae_px`` / ``box_h_mae_px`` as |prediction - target| x stride on the
raw size channels: under the log encoding that is |delta ln(side/stride)| x stride, NOT pixels, and the summary's
``direction_b.dev_box_mae_units`` says so. (3) ``--init`` / ``--init-partial`` refuse a state whose recorded box encoding
(summary.json, direction_b_options.json or qat_record.json next to it) is not the one this run trains, unless ``--reset-box-channels`` is given.

    .venv/bin/python -B -m software.public_data.train_public --task plate_roi128x192 --data public:<built> \
        --out <new dir> --max-steps 4000 --device mps
"""
from __future__ import annotations

import argparse
import hashlib
import json
import math
import re
from pathlib import Path
import sys
from typing import Any, Callable, Mapping

import torch

from software.ml.losses import OCR_ALPHABET
from software.ml.preprocess import canonical_sha256
from software.ml.scnn_dataset import ScnnDataset
from software.training.augment import build_policy
from software.training.checkpoint import load_checkpoint
from software.training.data import TrainingSource
from software.training.dev_model import build_dev_model
from software.training.loop import PILOT_CONFIG_PATH, Trainer, TrainConfig

from .coarse_box_b import BOX_ENCODINGS, COARSE_LOSSES, DirectionBLoss, recorded_box_encoding, reset_size_channels
from .coarse_graph_v2 import INIT_SEED, RESIDUAL_INIT_SCALE, load_partial_state, residual_branch_nodes
from .coarse_graphs import COARSE_GRAPH_IDS, RESIDUAL_GRAPH_IDS, TASK as COARSE_TASK, build_graph_model
from .dataset import CHAR_REPEAT_KEY, PublicDataset, derived_totals

REPO = Path(__file__).resolve().parents[2]
RC3_CONFIG = "data/curated/scnn_training_v1/work/dataset_completion002/writer/rc3/adapter/config.final.json"
RC3_CONFIG_SHA256 = "4f91530378a7c2f755976890d615e22c5ba14367465282d0419f7ad9599e8b1c"
GRAPH = {"perception_coarse": "perception_coarse_dev_v1", "helmet_roi96": "helmet_roi96_dev_v1",
         "plate_roi128x192": "plate_roi128x192_dev_v1", "ocr_line32x160": "ocr_line32x160_dev_v1"}
GRAPH_CHOICES = tuple(sorted({*GRAPH.values(), *COARSE_GRAPH_IDS}))


def resolve_graph(task: str, graph: str | None = None) -> str:
    """Dev graph id of a run: the task's default (``GRAPH``) or an explicitly named graph of the same task (any id of
    ``COARSE_GRAPH_IDS``, i.e. v2, A90 or A95, for ``perception_coarse``)."""
    default = GRAPH[task]
    if graph is None or graph == default:
        return default
    if task == COARSE_TASK and graph in COARSE_GRAPH_IDS:
        return graph
    others = ", ".join(repr(g) for g in COARSE_GRAPH_IDS if g != default)
    raise ValueError(f"graph {graph!r} does not belong to task {task!r} (its graph is {default!r}"
                     + (f" or one of {others}" if task == COARSE_TASK else "") + ")")


class CombinedDataset:
    """Concatenation of adapters for one task and role; pins are the canonical hash of the parts' pins."""

    def __init__(self, parts: list[Any]) -> None:
        self.parts = parts
        self.records = tuple(row for part in parts for row in part.records)
        self._index = [(p, i) for p, part in enumerate(parts) for i in range(len(part))]
        self.config = {key: {"sha256": canonical_sha256([part.config[key]["sha256"] for part in parts])}
                       for key in ("records", "splits")}
        self.config_pin = {"path": "combined:" + "+".join(str(part.config_pin["path"]) for part in parts),
                           "sha256": canonical_sha256([part.config_pin["sha256"] for part in parts])}
        members = [row["sample_id"] for row in self.records]
        part_members = [getattr(part, "membership_sha256", None) for part in parts]
        # the parts' memberships carry their train-only options (see PublicDataset); plain id lists stay as before
        self.membership_sha256 = (canonical_sha256(members) if all(
            m in (None, canonical_sha256([row["sample_id"] for row in part.records])) for m, part in zip(part_members, parts))
            else canonical_sha256({"members": members, "parts": part_members}))

    def __len__(self) -> int:
        return len(self._index)

    def __getitem__(self, index: int):
        part, inner = self._index[index]
        return self.parts[part][inner]

    def pin_draw_count(self, index: int, count: int) -> None:
        """Pin the draw count of row ``index`` in the part that owns it (``PublicDataset.pin_draw_count``; audit fix
        07/11/2026). A part without draws (the rc3 adapter, an empty view) has nothing to pin."""
        part, inner = self._index[index]
        pin = getattr(self.parts[part], "pin_draw_count", None)
        if pin is not None:
            pin(inner, count)


MIN_NEGATIVES = {"perception_coarse": 64, "plate_roi128x192": 16}     # floors of coarse_targets / encode_plate
COARSE_CATEGORIES = ("vehicle", "rider", "head")


def parse_max_box(text: str | None) -> dict[str, float] | None:
    """'vehicle=256,rider=224,head=96' -> {category: letterboxed px}; unknown keys and non-positive sizes raise."""
    if not text:
        return None
    sizes: dict[str, float] = {}
    for item in text.split(","):
        key, sep, value = item.partition("=")
        key = key.strip()
        if not sep or key not in COARSE_CATEGORIES or key in sizes:
            raise ValueError(f"--coarse-max-box item {item.strip()!r}: use category=pixels with categories {COARSE_CATEGORIES}")
        sizes[key] = float(value.strip())
        if not (math.isfinite(sizes[key]) and sizes[key] > 0):
            raise ValueError(f"--coarse-max-box {key} must be a positive finite size")
    return sizes


def resume_dir_ok(resume: Path | None, out: Path | None) -> bool:
    """A resume continues in the run directory of its checkpoint (<out>/checkpoints/step_*.pt)."""
    return resume is None or out is None or Path(resume).resolve().parent.parent == Path(out).resolve()


def free_output_names(out: Path, resume: Path | None, global_step: int) -> tuple[Path, Path]:
    """Summary and best-weights paths of this invocation; a resume never replaces earlier files (a counter is added)."""
    if resume is None:
        return out / "summary.json", out / "best_model_state_DEV_ONLY.pt"
    for attempt in range(1, 1000):
        suffix = f"_resume_{global_step:08d}" + ("" if attempt == 1 else f"_{attempt}")
        names = (out / f"summary{suffix}.json", out / f"best_model_state_DEV_ONLY{suffix}.pt")
        if not any(path.exists() for path in names):
            return names
    raise FileExistsError("no free resume output name")


class EmptyView:
    """No rows of an adapter, with its pins (a run that reads only the other parts of an approved ``--data`` list)."""

    def __init__(self, base: Any) -> None:
        self.config, self.config_pin, self.records = base.config, base.config_pin, ()

    def __len__(self) -> int:
        return 0

    def __getitem__(self, index: int):
        raise IndexError(index)


def load_data(task: str, specs: list[str], role: str, cache_dir: Path | None, max_items: int | None = None,
              negative_ratio: float | None = None, rc3_rows: bool = True, plate_regression_cells: str = "centre",
              ocr_corner_jitter: float = 0.0, coarse_positive_cells: str = "centre",
              coarse_central_radius: int | None = None, coarse_max_box_px: dict | None = None,
              class_repeat: dict[str, int] | None = None, coarse_hflip: bool = False,
              dataset_repeat: dict[str, int] | None = None, char_repeat: dict[str, int] | None = None,
              draw_salt: str | None = None, coarse_box_encoding: str = "linear") -> Any:
    if role not in ("internal_train", "internal_validation"):
        raise ValueError("Training reads internal_train and internal_validation only; public_test is for evaluate_public")
    parts = []
    for spec in specs:
        if spec == "rc3":
            if rc3_rows:
                parts.append(ScnnDataset(REPO, RC3_CONFIG, RC3_CONFIG_SHA256, graph_id=task, split=role))
            else:   # the adapter's pins do not depend on the task; helmet has admitted rows in both roles
                parts.append(EmptyView(ScnnDataset(REPO, RC3_CONFIG, RC3_CONFIG_SHA256, graph_id="helmet_roi96", split=role)))
        elif spec.startswith("public:"):
            parts.append(PublicDataset(spec[len("public:"):], task, role, cache_dir=cache_dir, max_items=max_items,
                                       negative_ratio=negative_ratio, plate_regression_cells=plate_regression_cells,
                                       ocr_corner_jitter=ocr_corner_jitter, coarse_positive_cells=coarse_positive_cells,
                                       coarse_central_radius=coarse_central_radius, coarse_max_box_px=coarse_max_box_px,
                                       class_repeat=class_repeat if role == "internal_train" else None,
                                       coarse_hflip=coarse_hflip and role == "internal_train",
                                       dataset_repeat=dataset_repeat if role == "internal_train" else None,
                                       char_repeat=char_repeat if role == "internal_train" else None,
                                       draw_salt=draw_salt if role == "internal_train" else None,
                                       coarse_box_encoding=coarse_box_encoding))
        else:
            raise ValueError(f"Unknown data spec {spec!r} (rc3 or public:<built dir>)")
    public = [part for part in parts if isinstance(part, PublicDataset)]
    if role == "internal_train" and (class_repeat or dataset_repeat or char_repeat) and not public:
        raise ValueError("repeat options act on public:<built dir> parts only, and none is given")
    if role == "internal_train":
        for option, flag in (("class_repeat", "--class-repeat"), ("dataset_repeat", "--dataset-repeat"),
                             ("char_repeat", "--ocr-char-repeat")):
            keys = sorted({key for part in public for key in part.repeat_matches.get(option, {})})
            unmatched = [key for key in keys if not sum(part.repeat_matches[option].get(key, 0) for part in public)]
            if unmatched:
                present = sorted({row["dataset"] for part in public for row in part.records}) if option == "dataset_repeat" else None
                raise ValueError(f"{flag} keys match no {task} train row: {unmatched}"
                                 + (f"; datasets present: {present}" if present else ""))
    return parts[0] if len(parts) == 1 else CombinedDataset(parts)


def resume_draw_salt(checkpoint: dict) -> str | None:
    """Key space of a resumed run's flips, jitters and negative subsets (see PublicDataset.draw_salt).

    Inside epoch 0 none is needed: the rows trained before the checkpoint are not visited again in that epoch and the
    others meet the same access counts as in an uninterrupted run, so the resume is exact. From epoch 1 on the counters
    of a new process would replay draws already trained on; a salt named after the checkpoint's global step moves
    every draw into a key space no earlier process of the run used, also after chained resumes or a checkpoint in the
    middle of an epoch."""
    if int(checkpoint["epoch"]) == 0:
        return None
    return f"resume@step{int(checkpoint['global_step'])}"


def pilot_data_order_seed() -> int:
    """The pilot config's default ``data_order_seed`` (what a run without --data-order-seed uses)."""
    return int(json.loads(PILOT_CONFIG_PATH.read_bytes())["reproducibility"]["data_order_seed"])


def run_draw_salt(data_order_seed: int | None, resume_salt: str | None, pilot_default: int) -> str | None:
    """``draw_salt`` of the train role (PublicDataset): ``order<seed>`` for a --data-order-seed other than the pilot
    default, joined by '/' with the resume salt of ``resume_draw_salt``. The order seed re-keys the epoch order and the
    photometric augmentation (software.training.loop) but not the dataset's negative subsets, flips and jitters, which
    are keyed by sample id, copy and per-process access count; without this salt a frame met by two runs of a chain
    would get the same negative cells in both. No option, or the default seed, keeps the unsalted key (draws exactly
    as before), and the salt enters no pin or membership."""
    order = None if data_order_seed is None or data_order_seed == pilot_default else f"order{data_order_seed}"
    return "/".join(part for part in (order, resume_salt) if part) or None


def applied_train_options(data: Any) -> list[dict]:
    """What each part of a train set really applies (the CLI values alone do not show that rc3 rows are never repeated
    or flipped): built directory and train options of every public part, row counts of the others."""
    parts = data.parts if isinstance(data, CombinedDataset) else [data]
    return [{"part": "public", "built": str(part.built_dir), "rows_before_repeats": part.rows_before_repeats,
             "rows": len(part), "train_options": part.train_options, "base_rows_matched": part.repeat_matches}
            if isinstance(part, PublicDataset) else
            {"part": type(part).__name__, "rows": len(part), "train_options": None} for part in parts]


def load_state(model: torch.nn.Module, path: Path) -> None:
    payload = torch.load(path, map_location="cpu", weights_only=True)
    state = payload.get("model_state", payload) if isinstance(payload, dict) else payload
    model.load_state_dict(state)


# Direction B options that change a run's trajectory but sit outside the frozen Trainer's resume identity (audit fix
# 07/11/2026, findings F4/F12): ``Trainer.config_sha256`` hashes the TrainConfig, the two source descriptions and, through
# the dataset pin, the box encoding; the loss object is installed afterwards and the loss kind, the IoU and L1 weights
# and the size-channel reset were in no identity. They are (1) folded into ``trainer.config_sha256`` right after the
# loss is installed, so every checkpoint of the run carries them and the Trainer's own resume check refuses a mismatch,
# and (2) written to ``direction_b_options.json`` in the run directory when the run starts, so a refusal can say which
# option differs even if the first segment was killed before it wrote a summary. A run without Direction B options
# (linear encoding, partial loss, no reset) has neither: its hash, files and summary are exactly as before.
DIRECTION_B_RECORD = "direction_b_options.json"
DIRECTION_B_SCHEMA = "EITS_PUBLIC_DIRECTION_B_RUN_1"
# the frozen CoarseMeter reports box_w_mae_px / box_h_mae_px as |prediction - target| x stride on the raw size channels
LOG_MAE_UNITS = {"fields": ["box_w_mae_px", "box_h_mae_px"],
                 "meaning": "mean |delta ln(side/stride)| x stride, NOT pixels",
                 "why": "the frozen software.training.evaluate.CoarseMeter multiplies |prediction - target| by the stride "
                        "on the raw size channels; under --coarse-box-encoding log those channels hold ln(side/stride), so "
                        "the value does not depend on the box size and is not comparable with a linear-encoding run "
                        "(pixels there, ln units x stride here); decoded boxes: evaluate_public --objects --box-encoding log",
                 "where": "dev_history.jsonl, the report of every checkpoint, summary.json result.dev_history / result.best"}


def options_record_encoding(state: Path | str) -> tuple[str | None, str | None]:
    """(box encoding, record path) of the ``direction_b_options.json`` in the directory of a state or of its parent (a
    checkpoint of a run killed before it wrote its summary), or (None, None)."""
    path = Path(state).resolve()
    for directory in (path.parent, path.parent.parent):
        record = directory / DIRECTION_B_RECORD
        if record.is_file():
            try:
                value = json.loads(record.read_text(encoding="utf-8")).get("box_encoding")
            except (OSError, ValueError, AttributeError):
                continue
            if value in BOX_ENCODINGS:
                return value, str(record)
    return None, None


def init_encoding_refusal(state: Path | str, encoding: str, reset: bool) -> str | None:
    """Why a run that trains the box ``encoding`` may not start from ``state`` (None: it may); audit fix 07/11/2026.

    The encoding of the size channels is not inside a bare state_dict: a linear state read as log sizes (or the reverse)
    trains on mismatched size channels without any error. The records next to the state (``coarse_box_b``:
    ``recorded_box_encoding``) say how it was trained; a state without a record is accepted, nothing says it differs.
    ``--reset-box-channels`` is the supported way to carry a linear state into a log run and is never refused here.
    A checkpoint of a Direction B run that was killed before it wrote a summary is covered by its
    ``direction_b_options.json``."""
    recorded, record = recorded_box_encoding(state)
    if recorded is None:
        recorded, record = options_record_encoding(state)
    if recorded is None or recorded == encoding or reset:
        return None
    return (f"{state} was recorded with box encoding {recorded!r} (record {record}) but this run trains {encoding!r}: "
            "pass the matching --coarse-box-encoding, or --reset-box-channels to carry a linear state into a log run")


def direction_b_identity(args: Any) -> dict[str, Any]:
    """Direction B options of this invocation (what ``direction_b_resume_refusal`` compares and the Trainer hash folds)."""
    return {"schema": DIRECTION_B_SCHEMA, "box_encoding": args.coarse_box_encoding, "coarse_loss": args.coarse_loss,
            "iou_weight": args.iou_weight, "box_l1_weight": args.box_l1_weight,
            "reset_box_channels": bool(args.reset_box_channels)}


def fold_direction_b_identity(config_sha256: str, identity: Mapping[str, Any]) -> str:
    """The Trainer's resume identity extended by the Direction B options (stored in every checkpoint it writes)."""
    return canonical_sha256({"config_sha256": config_sha256, "direction_b": dict(identity)})


def write_direction_b_record(out: Path, identity: Mapping[str, Any]) -> Path:
    """Record the options of a fresh run in its directory (never replaces an existing record)."""
    path = Path(out) / DIRECTION_B_RECORD
    if not path.exists():
        path.write_text(json.dumps(dict(identity), indent=1, sort_keys=True) + "\n", encoding="utf-8")
    return path


def direction_b_resume_refusal(out: Path, identity: Mapping[str, Any] | None) -> str | None:
    """Why a ``--resume`` in run directory ``out`` may not continue with these Direction B options (None: it may).

    ``identity`` is None for an invocation without Direction B options. A run directory without a record was started
    without them (or before the record existed), so it can only be continued without them; a record must be repeated
    exactly, key by key. The Trainer's own resume check refuses the same mismatches through the folded hash; this check
    runs first and names the options."""
    path = Path(out) / DIRECTION_B_RECORD
    recorded: Mapping[str, Any] | None = None
    if path.exists():
        try:
            recorded = json.loads(path.read_text(encoding="utf-8"))
        except (OSError, ValueError) as error:
            return f"{path} cannot be read ({error}); a resume needs the Direction B options of the run it continues"
        if not isinstance(recorded, dict):
            return f"{path} is not a Direction B record"
    if recorded is None:
        if identity is None:
            return None
        return (f"the run in {out} has no Direction B record: it was started without Direction B options (or before "
                f"{DIRECTION_B_RECORD} existed), and a resume cannot add them")
    if identity is None:
        return (f"the run in {out} was started with Direction B options (encoding {recorded.get('box_encoding')!r}, loss "
                f"{recorded.get('coarse_loss')!r}, iou {recorded.get('iou_weight')!r}, l1 {recorded.get('box_l1_weight')!r}, "
                f"reset {recorded.get('reset_box_channels')!r}); a resume must repeat them")
    differing = [f"{key}: run {recorded.get(key)!r}, this invocation {identity.get(key)!r}"
                 for key in sorted(set(recorded) | set(identity)) if recorded.get(key) != identity.get(key)]
    if differing:
        return f"the Direction B options differ from those of the run being resumed in {out} ({'; '.join(differing)})"
    return None


def at_run_start(trainer: Any, action: Callable[[], None]) -> bool:
    """Run ``action`` when the frozen Trainer has made its run directory and is about to start the run.

    ``Trainer.fit`` calls ``_audit_train_data`` right after it created the directory and before any file of the run
    exists (a resume included), which is where a record that must exist even if the run is killed later has to be
    written. Returns False for a trainer without that step (a test double); the caller then acts after ``fit``."""
    audit = getattr(trainer, "_audit_train_data", None)
    if audit is None:
        return False

    def audited(*args: Any, **kwargs: Any) -> Any:
        action()
        return audit(*args, **kwargs)

    trainer._audit_train_data = audited
    return True


def main() -> None:
    # the public_data code this process imported (hashed now, not after a run that may last until the files changed)
    code = {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in sorted(Path(__file__).parent.glob("*.py"))}
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--task", required=True, choices=sorted(GRAPH))
    parser.add_argument("--data", action="append", required=True, help="rc3 or public:<built dir>; repeat to combine")
    parser.add_argument("--out", type=Path)
    parser.add_argument("--init", type=Path, help="state_dict (or file with model_state) to start from")
    parser.add_argument("--graph", choices=GRAPH_CHOICES,
                        help="dev graph of the task (default: its v1 graph); perception_coarse also takes the Direction A "
                             "graph perception_coarse_dev_v2 and the PM1-budgeted perception_coarse_dev_a90 / _a95")
    parser.add_argument("--init-partial", type=Path,
                        help="warm start: copy only the tensors of this state whose name and shape match the graph "
                             "(e.g. v1 coarse weights into v2); excludes --init and --resume")
    parser.add_argument("--max-steps", type=int, default=4000)
    parser.add_argument("--eval-every", type=int, default=16)
    parser.add_argument("--lr", type=float, default=3e-4)
    parser.add_argument("--weight-decay", type=float, default=1e-4)
    parser.add_argument("--warmup", type=int, default=0)
    parser.add_argument("--device", default="auto")
    parser.add_argument("--threads", type=int, help="torch CPU threads (a CPU run next to MPS runs); not part of any identity")
    parser.add_argument("--max-seconds", type=float, default=1800.0)
    parser.add_argument("--data-order-seed", type=int,
                        help="seed of the train order and augmentation (default: the pilot config's data_order_seed); "
                             "each fresh run starts at epoch 0, so give every run of a chain its own value (TASKS Q9); "
                             "a non-default value also salts the negative-subset/flip/jitter draws")
    parser.add_argument("--sequence-frames", type=int, default=None)
    parser.add_argument("--cache-dir", type=Path)
    parser.add_argument("--resume", type=Path)
    parser.add_argument("--print-pins", action="store_true")
    parser.add_argument("--dev-limit", type=int, help="deterministic subset of each public dev part (in-loop DEV cost); "
                                                      "0 = no public dev rows (DEV of the rc3 part only)")
    parser.add_argument("--train-limit", type=int, help="deterministic subset of each public train part (balance with rc3)")
    parser.add_argument("--negative-ratio", type=float,
                        help="train role only: keep at most max(floor, ratio x positive cells) background cells per "
                             "channel; floor 64 (coarse) or 16 (plate)")
    parser.add_argument("--plate-regression-cells", choices=("centre", "inside"), default="centre",
                        help="inside: corner offsets also on every cell inside the plate quad (train and DEV targets)")
    parser.add_argument("--ocr-corner-jitter", type=float, default=0.0,
                        help="train role: each corner moves by up to this fraction of the plate width/height (0..0.2)")
    parser.add_argument("--coarse-positive-cells", choices=("centre", "central"), default="centre",
                        help="central: positives and boxes also on the central 40 %% cells of each object (train and DEV)")
    parser.add_argument("--coarse-central-radius", type=int, help="cap central cells to this radius around the centre")
    parser.add_argument("--coarse-max-box", help="ignore larger objects, e.g. vehicle=256,rider=224,head=96 (letterbox px)")
    parser.add_argument("--class-repeat", help="helmet train role: e.g. no_helmet=3 serves those crops 3 times per epoch")
    parser.add_argument("--coarse-hflip", action="store_true", help="coarse train role: 50 %% horizontal flips")
    parser.add_argument("--dataset-repeat", help="train role: e.g. helmet_osf=3 serves that dataset's rows 3 times per epoch")
    parser.add_argument("--ocr-char-repeat", help="OCR train role: e.g. F=4 serves plates containing F 4 times per epoch; "
                                                  "0:B=4 only plates whose first character is B")
    parser.add_argument("--no-rc3-rows", action="store_true",
                        help="keep the rc3 part's pins but read none of its rows (e.g. coarse beside helmet/OCR runs)")
    parser.add_argument("--coarse-box-encoding", choices=BOX_ENCODINGS, default="linear",
                        help="coarse size channels: linear w/stride (default, as before) or log ln(w/stride) (Direction B)")
    parser.add_argument("--coarse-loss", choices=COARSE_LOSSES, default="partial",
                        help="partial: PartialTaskLoss as before; ciou/giou: Direction B IoU loss on the box channels")
    parser.add_argument("--iou-weight", type=float, default=1.0, help="Direction B: weight of the mean (1 - IoU term)")
    parser.add_argument("--box-l1-weight", type=float, default=0.0,
                        help="Direction B: weight of smooth L1 on the four raw box channels (0: none)")
    parser.add_argument("--reset-box-channels", action="store_true",
                        help="with --init/--init-partial and --coarse-box-encoding log: zero the size rows of both heads")
    parser.add_argument("--bce-weight", type=float)
    parser.add_argument("--regression-weight", type=float)
    parser.add_argument("--selection-metric", help="DEV metric that picks the best checkpoint (default: the task's)")
    parser.add_argument("--selection-mode", choices=("max", "min"))
    args = parser.parse_args()
    if args.threads is not None:
        if args.threads < 1:
            parser.error("--threads must be positive")
        torch.set_num_threads(args.threads)
    try:
        max_box = parse_max_box(args.coarse_max_box)
    except ValueError as error:
        parser.error(str(error))
    class_repeat = None
    if args.class_repeat:
        try:
            class_repeat = {k.strip(): int(v) for k, v in (item.split("=") for item in args.class_repeat.split(","))}
        except ValueError:
            parser.error("--class-repeat: use label=count,...")
        if any(k not in ("helmet", "no_helmet", "unverifiable") or v < 1 for k, v in class_repeat.items()):
            parser.error("--class-repeat labels: helmet, no_helmet, unverifiable; counts >= 1")
        if args.task != "helmet_roi96":
            parser.error("--class-repeat is for --task helmet_roi96")
    if args.coarse_hflip and args.task != "perception_coarse":
        parser.error("--coarse-hflip is for --task perception_coarse")
    if args.negative_ratio is not None and args.task not in MIN_NEGATIVES:
        parser.error("--negative-ratio is for --task perception_coarse or plate_roi128x192")
    if args.ocr_corner_jitter and args.task != "ocr_line32x160":
        parser.error("--ocr-corner-jitter is for --task ocr_line32x160")
    dataset_repeat = None
    if args.dataset_repeat:
        try:
            dataset_repeat = {k.strip(): int(v) for k, v in (item.split("=") for item in args.dataset_repeat.split(","))}
        except ValueError:
            parser.error("--dataset-repeat: use dataset=count,...")
        if any(v < 1 for v in dataset_repeat.values()):
            parser.error("--dataset-repeat counts must be >= 1")
    char_repeat = None
    if args.ocr_char_repeat:
        try:
            char_repeat = {k.strip(): int(v) for k, v in (item.split("=") for item in args.ocr_char_repeat.split(","))}
        except ValueError:
            parser.error("--ocr-char-repeat: use char=count,...")
        if args.task != "ocr_line32x160" or any(not re.fullmatch(CHAR_REPEAT_KEY, k) or k[-1] not in OCR_ALPHABET or v < 1
                                                 for k, v in char_repeat.items()):
            parser.error(f"--ocr-char-repeat: OCR task only, keys 'C' (anywhere) or 'position:C' with C in {OCR_ALPHABET}, "
                         "counts >= 1")
    if args.negative_ratio is not None and not args.negative_ratio > 0:
        parser.error("--negative-ratio must be positive")
    if not 0.0 <= args.ocr_corner_jitter <= 0.2:
        parser.error("--ocr-corner-jitter must be within [0, 0.2]")
    if args.coarse_central_radius is not None and args.coarse_central_radius < 0:
        parser.error("--coarse-central-radius must be >= 0")
    direction_b = args.coarse_box_encoding != "linear" or args.coarse_loss != "partial" or args.reset_box_channels
    if direction_b and args.task != "perception_coarse":
        parser.error("--coarse-box-encoding, --coarse-loss and --reset-box-channels are for --task perception_coarse")
    if args.reset_box_channels and (args.coarse_box_encoding != "log" or (args.init is None and args.init_partial is None)):
        parser.error("--reset-box-channels needs --coarse-box-encoding log and --init or --init-partial")
    if args.coarse_loss == "partial" and (args.iou_weight != 1.0 or args.box_l1_weight != 0.0):
        parser.error("--iou-weight and --box-l1-weight belong to --coarse-loss ciou|giou")
    if not (args.iou_weight >= 0 and args.box_l1_weight >= 0 and math.isfinite(args.iou_weight + args.box_l1_weight)):
        parser.error("--iou-weight and --box-l1-weight must be finite and >= 0")
    if args.data_order_seed is not None and args.data_order_seed < 0:
        parser.error("--data-order-seed must be >= 0")
    try:
        graph_id = resolve_graph(args.task, args.graph)
    except ValueError as error:
        parser.error(str(error))
    if args.init_partial is not None and (args.init is not None or args.resume is not None):
        parser.error("--init-partial excludes --init and --resume (each sets the initial weights)")
    if not resume_dir_ok(args.resume, args.out):
        parser.error("--resume continues in the run directory of its checkpoint: pass that directory as --out")
    for option, state in (("--init", args.init), ("--init-partial", args.init_partial)):
        if state is not None and Path(state).is_file():
            refusal = init_encoding_refusal(state, args.coarse_box_encoding, args.reset_box_channels)
            if refusal:
                parser.error(f"{option}: {refusal}")
    identity = direction_b_identity(args) if direction_b else None
    if args.resume is not None and args.out is not None:
        refusal = direction_b_resume_refusal(Path(args.out), identity)
        if refusal:
            parser.error(f"--resume: {refusal}")
    draw_salt = run_draw_salt(args.data_order_seed,
                              None if args.resume is None else resume_draw_salt(load_checkpoint(args.resume)),
                              pilot_data_order_seed())
    try:
        train_data = load_data(args.task, args.data, "internal_train", args.cache_dir, args.train_limit,
                               negative_ratio=args.negative_ratio, rc3_rows=not args.no_rc3_rows,
                               plate_regression_cells=args.plate_regression_cells, ocr_corner_jitter=args.ocr_corner_jitter,
                               coarse_positive_cells=args.coarse_positive_cells,
                               coarse_central_radius=args.coarse_central_radius, coarse_max_box_px=max_box,
                               class_repeat=class_repeat, coarse_hflip=args.coarse_hflip, dataset_repeat=dataset_repeat,
                               char_repeat=char_repeat, draw_salt=draw_salt,
                               coarse_box_encoding=args.coarse_box_encoding)
        dev_data = load_data(args.task, args.data, "internal_validation", args.cache_dir, args.dev_limit,
                             rc3_rows=not args.no_rc3_rows, plate_regression_cells=args.plate_regression_cells,
                             coarse_positive_cells=args.coarse_positive_cells,
                             coarse_central_radius=args.coarse_central_radius, coarse_max_box_px=max_box,
                             coarse_box_encoding=args.coarse_box_encoding)
    except ValueError as error:
        parser.error(str(error))
    pins = {"approved_split_manifest_sha256": train_data.config["splits"]["sha256"],
            "approved_annotation_manifest_sha256": train_data.config["records"]["sha256"],
            "train_items": len(train_data), "dev_items": len(dev_data)}
    if args.print_pins:
        print(json.dumps(pins, indent=1))
        return
    if args.out is None:
        parser.error("--out is required for training")
    # graphs with residual blocks (v2, A90, A95) only: trained from scratch (no --init/--resume) their residual
    # branches start near identity
    from_scratch = args.init is None and args.resume is None
    model = (build_graph_model(graph_id, for_training=from_scratch, seed=INIT_SEED) if graph_id in RESIDUAL_GRAPH_IDS
             else build_dev_model(graph_id))
    if args.init is not None:
        load_state(model, args.init)
    partial = None if args.init_partial is None else load_partial_state(model, args.init_partial)
    reset = reset_size_channels(model) if args.reset_box_channels else None
    graph_options: dict[str, Any] = {}
    if args.graph is not None:
        graph_options["graph_id"] = graph_id
    if graph_id in RESIDUAL_GRAPH_IDS:
        graph_options["residual_init"] = ({"scale": RESIDUAL_INIT_SCALE, "seed": INIT_SEED,
                                           "nodes": residual_branch_nodes(model.graph),
                                           "applied_before_any_partial_load": True} if from_scratch else None)
    if partial is not None:
        graph_options["init_partial"] = {
            "path": str(args.init_partial), "sha256": hashlib.sha256(Path(args.init_partial).read_bytes()).hexdigest(),
            **partial}
        residual = graph_options.get("residual_init")
        if residual:       # a residual-branch conv whose name and shape fit the source is the source's, not near identity
            residual["overwritten_by_init_partial"] = [n for n in residual["nodes"]
                                                       if f"nodes.{n}.conv.weight" in partial["loaded"]]
    overrides: dict[str, Any] = {"learning_rate": args.lr, "weight_decay": args.weight_decay, "warmup_steps": args.warmup,
                                 "device": args.device, "max_seconds": args.max_seconds, "divergence_factor": 10.0}
    if args.sequence_frames is not None:
        overrides["sequence_frames"] = args.sequence_frames
    if args.data_order_seed is not None:
        overrides["data_order_seed"] = args.data_order_seed
    for key in ("bce_weight", "regression_weight", "selection_metric", "selection_mode"):
        if getattr(args, key) is not None:
            overrides[key] = getattr(args, key)
    config = TrainConfig.from_pilot(args.task, max_steps=args.max_steps, eval_every=args.eval_every, **overrides)
    train_source = TrainingSource(train_data, task=args.task, split="train", augment=build_policy(args.task))
    dev_source = TrainingSource(dev_data, task=args.task, split="dev")
    trainer = Trainer(model, train_source, dev_source, config, args.out)
    loss_record = None
    if args.coarse_loss != "partial":
        # Direction B: the frozen Trainer ran every gate in __init__; only its loss object is replaced (loss_fn is
        # not part of what fit() re-checks by identity). The trajectory identity is recorded in the summary below.
        trainer.loss_fn = DirectionBLoss(kind=args.coarse_loss, box_encoding=args.coarse_box_encoding,
                                         bce_weight=config.bce_weight, iou_weight=args.iou_weight,
                                         l1_weight=args.box_l1_weight, regression_weight=config.regression_weight)
        loss_record = trainer.loss_fn.describe()
    if identity is not None:
        # audit fix 07/11/2026 (F4/F12): the loss kind, the IoU/L1 weights and the reset are in no identity of the frozen
        # Trainer; fold them into the hash every checkpoint stores and the resume compares, and record them in the run
        # directory when the run starts (a resume repeats the first segment's options, see direction_b_resume_refusal)
        trainer.config_sha256 = fold_direction_b_identity(trainer.config_sha256, identity)
        if args.resume is None:
            at_run_start(trainer, lambda: write_direction_b_record(Path(args.out), identity))
    result = trainer.fit(resume_from=args.resume)
    if identity is not None and args.resume is None:
        write_direction_b_record(Path(args.out), identity)     # a trainer without the start step; never replaces
    summary = {"task": args.task, "data": args.data, "pins": pins, "argv": sys.argv,
               "init": None if args.init is None else {"path": str(args.init),
                                                       "sha256": hashlib.sha256(Path(args.init).read_bytes()).hexdigest()},
               "resume": None if args.resume is None else str(args.resume), **graph_options,
               **({"direction_b": {"box_encoding": args.coarse_box_encoding, "coarse_loss": args.coarse_loss,
                                   "loss": loss_record, "reset_size_channels": reset,
                                   "run_identity": identity, "identity_record": DIRECTION_B_RECORD,
                                   "identity_folded_into_resume_hash": True,
                                   **({"dev_box_mae_units": LOG_MAE_UNITS} if args.coarse_box_encoding == "log" else {}),
                                   "owner_request": "07/11/2026 chat: Huong B (log-scale box, CIoU/GIoU) on A90/A95"}}
                  if direction_b else {}),
               "data_parameters": {"negative_ratio": args.negative_ratio,
                                   "negative_floor": MIN_NEGATIVES.get(args.task) if args.negative_ratio else None,
                                   "dev_limit": args.dev_limit,
                                   "rc3_rows": not args.no_rc3_rows,
                                   "plate_regression_cells": args.plate_regression_cells,
                                   "ocr_corner_jitter": args.ocr_corner_jitter,
                                   "coarse_positive_cells": args.coarse_positive_cells,
                                   "coarse_central_radius": args.coarse_central_radius, "coarse_max_box_px": max_box,
                                   "class_repeat": class_repeat, "coarse_hflip": args.coarse_hflip,
                                   "dataset_repeat": dataset_repeat, "ocr_char_repeat": char_repeat,
                                   "draw_salt": draw_salt, "applied_train_options": applied_train_options(train_data),
                                   "train_limit": args.train_limit, "cache_dir": None if args.cache_dir is None else str(args.cache_dir),
                                   "sequence_frames": args.sequence_frames},
               "derived_by_builder": {"train": derived_totals(train_data.records), "dev": derived_totals(dev_data.records)},
               "public_data_code_sha256": code,
               "config": config.identity(), "result": result.to_dict(), "product_weights": False,
               "scope": "PUBLIC_DATA_DEVELOPMENT_ROUND_20261101; dev-only weights; closes no gate"}
    out = Path(args.out)
    summary_path, weights_path = free_output_names(out, args.resume, result.global_step)
    checkpoint = (result.best or {}).get("checkpoint")
    if checkpoint:
        path = Path(checkpoint["path"] if isinstance(checkpoint, dict) else checkpoint)
        payload = load_checkpoint(path if path.is_absolute() else out / path)
        torch.save(payload["model_state"], weights_path)
    summary_path.write_text(json.dumps(summary, indent=1, sort_keys=True, default=str) + "\n")
    best = None if not result.best else {"step": result.best.get("step"), "metrics": result.best.get("report", {}).get("metrics")}
    print(json.dumps({"status": result.status, "steps": result.global_step, "best": best,
                      "elapsed_seconds_total": result.elapsed_seconds_total, "device": result.device}, default=str))


if __name__ == "__main__":
    main()
