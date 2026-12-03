"""Shared writer of a built public directory: records.jsonl, splits.json, config.json (with pins) and a report."""
from __future__ import annotations

from collections import Counter
import datetime as _dt
import hashlib
import json
import os
from pathlib import Path
from typing import Any, Iterable, Mapping

from .dataset import CONFIG_SCHEMA, RECORD_SCHEMA, ROLES, SPLITS_SCHEMA, sha256_file

# Root of the downloaded public datasets; image paths in the records are relative to it (override per machine).
DATASETS_ROOT = Path(os.environ.get("EITS_PUBLIC_DATASETS_ROOT", "/Users/m1/Documents/EITS-public-datasets"))


def stable_unit(text: str) -> float:
    """Deterministic number in [0, 1) from a string (for group-level split assignment)."""
    return int.from_bytes(hashlib.sha256(text.encode()).digest()[:8], "little") / 2.0 ** 64


def role_by_hash(group_id: str, dev: float = 0.1, test: float = 0.1) -> str:
    u = stable_unit("split|" + group_id)
    return "public_test" if u < test else ("internal_validation" if u < test + dev else "internal_train")


def dumps(row: Mapping[str, Any]) -> str:
    return json.dumps(row, sort_keys=True, separators=(",", ":"), ensure_ascii=True, allow_nan=False)


def write_built(out_dir: Path, records: Iterable[dict[str, Any]], groups: Mapping[str, str], *,
                policy: Mapping[str, Any], datasets: list[Mapping[str, Any]], root: Path = DATASETS_ROOT) -> dict[str, Any]:
    """Write a new built directory (refuses an existing one) and return its report.

    Every check runs before the directory is created, so a rejected build leaves nothing behind. ``splits.json`` keeps
    every registered group (also groups whose records were all filtered); the report counts both.
    """
    out_dir = Path(out_dir)
    if out_dir.exists():
        raise FileExistsError(f"{out_dir} exists; a built directory is never overwritten")
    rows = sorted(records, key=lambda row: row["sample_id"])
    ids = [row["sample_id"] for row in rows]
    if len(ids) != len(set(ids)):
        raise ValueError("Duplicate sample_id")
    media: dict[str, str] = {}
    counts: Counter = Counter()
    for row in rows:
        if row.get("schema") != RECORD_SCHEMA or row["split"] not in ROLES or groups.get(row["group_id"]) != row["split"]:
            raise ValueError("Record schema, role or group assignment is inconsistent")
        digest = row["image"]["sha256"]
        if media.setdefault(digest, row["group_id"]) != row["group_id"]:
            raise ValueError("One image crosses two leakage groups")
        counts[(row["graph_id"], row["dataset"], row["split"])] += 1
    out_dir.mkdir(parents=True, exist_ok=False)
    with open(out_dir / "records.jsonl", "w", encoding="ascii") as handle:
        for row in rows:
            handle.write(dumps(row) + "\n")
    (out_dir / "splits.json").write_text(dumps({"schema": SPLITS_SCHEMA, "groups": dict(sorted(groups.items()))}) + "\n",
                                         encoding="ascii")
    config = {"schema": CONFIG_SCHEMA, "root": str(root),
              "records": {"path": "records.jsonl", "sha256": sha256_file(out_dir / "records.jsonl")},
              "splits": {"path": "splits.json", "sha256": sha256_file(out_dir / "splits.json")},
              "policy": dict(policy), "datasets": datasets,
              "created_utc": _dt.datetime.now(_dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
              "scope": "PUBLIC_DATA_DEVELOPMENT_ROUND_20261101; not independent Vietnamese ground truth; closes no gate"}
    (out_dir / "config.json").write_text(json.dumps(config, indent=1, sort_keys=True) + "\n", encoding="ascii")
    report = {"records": len(rows), "groups": len(groups), "groups_with_records": len({row["group_id"] for row in rows}),
              "by_task_dataset_role": {"|".join(key): value for key, value in sorted(counts.items())},
              "config_sha256": sha256_file(out_dir / "config.json"),
              "records_sha256": config["records"]["sha256"], "splits_sha256": config["splits"]["sha256"]}
    (out_dir / "build_report.json").write_text(json.dumps(report, indent=1, sort_keys=True) + "\n", encoding="ascii")
    return report
