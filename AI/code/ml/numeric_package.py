"""Structural development numeric packages; uncalibrated values stay unset.

Package admission is a release identity check, not an execution or training
grant. Synthetic execution must supply a separate explicit synthetic-only
parameter identity. No defaults fill learned values, and no media are opened.
"""
from __future__ import annotations

import hashlib
from pathlib import Path
from typing import Any

from .dev_graphs import (ROOT, canonical_sha256, dev_graph_snapshot, graph_sha256,
                        owned_json, read_pinned_json)

DEFAULT_NUMERIC_PACKAGE_PATH = ROOT / "configs/dev/scnn_numeric_packages_v1.json"
DEFAULT_PROFILE_PATH = ROOT / "configs/dev/corridor_1tile_v1.json"
NUMERIC_BUNDLE_SCHEMA = "EITS_SCNN_DEV_NUMERIC_PACKAGES_1"
NUMERIC_PACKAGE_SCHEMA = "EITS_SCNN_DEV_NUMERIC_PACKAGE_1"
NUMERIC_PACKAGE_BUNDLE_SHA256 = 'd9e15d4d561324a2d17d621fd1ea557fe60db96eef802c287be7cbf6d3593cb1'
NUMERIC_PACKAGE_DIGESTS = {'perception_coarse_dev_v1': '1a7ea5442e49ff2c72294906fe4816f268a0c6379ae211ab7c8b29a6fc0bd824', 'perception_shared_helmet_ablation_dev_v1': 'c096f80960bb2380aa334d216c0fd6988c3f2258c864ddae60851b3b6d6dce49', 'helmet_roi96_dev_v1': 'ff517e3b0d8a0dffdb7615bfedb35e22dacd039e3452b46fc96e455281886e77', 'plate_roi128x192_dev_v1': '85cc2d66c76ed701c2b0d13d558269effb828ba59dca27557ab51abd590373d9', 'ocr_line32x160_dev_v1': '6334b6ebb32bd96df2a9feda4ed00d99a33a52c62b22a60e9919eaf6c3c63320'}
PROFILE_SCHEMA = "EITS_SCNN_DEV_CORRIDOR_PROFILE_1"
PROFILE_FILE_SHA256 = 'eccceca189fd23655dba22b0218926f49850e655d1b7c0294f4b74ab732ac9fc'
PROFILE_DIGEST = '707e729e246bda8ccb1a8822c40fa99889b8c4de80c0c8d3eab61997a3f728ba'


def package_sha256(package: dict) -> str:
    return canonical_sha256(package)


def profile_sha256(profile: dict) -> str:
    return canonical_sha256(profile)


def numeric_package_snapshot(package: Any, graph: Any) -> dict:
    graph = dev_graph_snapshot(graph)
    package = owned_json(package)
    if (type(package) is not dict or package.get("schema") != NUMERIC_PACKAGE_SCHEMA or
            package.get("graph_id") != graph["id"] or package.get("graph_sha256") != graph_sha256(graph) or
            package_sha256(package) != NUMERIC_PACKAGE_DIGESTS.get(graph["id"])):
        raise ValueError("DEV_NUMERIC_PACKAGE_IDENTITY")
    sources = (package["oracle_sources"] + package["hardware_contract_sources"] +
               [package["preprocessing"]["source"], package["head_order_source"]])
    for source in sources:
        if hashlib.sha256((ROOT / source["path"]).read_bytes()).hexdigest() != source["sha256"]:
            raise ValueError("DEV_NUMERIC_SOURCE_IDENTITY")
    return package


def load_numeric_packages(path: str | Path = DEFAULT_NUMERIC_PACKAGE_PATH) -> dict[str, dict]:
    from .dev_graphs import load_dev_graph_tables
    bundle = read_pinned_json(path, NUMERIC_PACKAGE_BUNDLE_SHA256, NUMERIC_BUNDLE_SCHEMA)
    packages = bundle.get("packages")
    graphs = load_dev_graph_tables()
    if type(packages) is not list or len(packages) != len(graphs):
        raise ValueError("DEV_NUMERIC_PACKAGE_SET")
    result = {}
    for package in packages:
        if type(package) is not dict or package.get("graph_id") not in graphs:
            raise ValueError("DEV_NUMERIC_PACKAGE_SET")
        graph_id = package["graph_id"]
        if graph_id in result:
            raise ValueError("DEV_NUMERIC_PACKAGE_DUPLICATE")
        result[graph_id] = numeric_package_snapshot(package, graphs[graph_id])
    return result


def load_development_profile(path: str | Path = DEFAULT_PROFILE_PATH) -> dict:
    profile = read_pinned_json(path, PROFILE_FILE_SHA256, PROFILE_SCHEMA)
    if profile_sha256(profile) != PROFILE_DIGEST:
        raise ValueError("DEV_PROFILE_IDENTITY")
    return profile


def _intersection_area(a, b):
    return max(0, min(a[2], b[2]) - max(a[0], b[0])) * max(0, min(a[3], b[3]) - max(a[1], b[1]))


def coverage_comparison(profile: dict | None = None) -> dict:
    """Geometry-only comparison against pinned frozen view/tile metadata.

    Rectangle coverage cannot infer object recall or preserved sampling detail.
    The required zoom view is recorded separately even when its source region
    lies within the selected full-frame tile. No labels or pixels are read.
    """
    profile = load_development_profile() if profile is None else owned_json(profile)
    if profile_sha256(profile) != PROFILE_DIGEST:
        raise ValueError("DEV_PROFILE_IDENTITY")
    source = profile["frozen_profile"]
    frozen = read_pinned_json(ROOT / source["path"], source["sha256"], "EITS_CORRIDOR_ROI_CONFIG_1")
    views = []
    for view_id, planned in profile["views"].items():
        original = frozen["views"][view_id]
        selected = planned["selected_tile_xyxy"]
        rows = []
        for tile_id in planned["frozen_required_tiles"]:
            zone = original["tiles_xyxy"][tile_id]
            area = (zone[2] - zone[0]) * (zone[3] - zone[1])
            covered = _intersection_area(selected, zone)
            same_sampling = zone == selected
            rows.append({"tile_id": tile_id, "source_rectangle_xyxy": zone,
                         "area_pixels": area, "covered_area_pixels": covered,
                         "source_area_coverage_ratio": [covered, area],
                         "source_area_fully_covered": covered == area,
                         "same_frozen_sampling_view_retained": same_sampling,
                         "comparison_scope": "SOURCE_RECTANGLE_AND_ZOOM_ONLY_NOT_PIXEL_TRANSFORM",
                         "object_recall": "VALUE_UNSET", "small_object_quality": "VALUE_UNSET"})
        views.append({"view_id": view_id, "jobs_per_frame": 1, "zones": rows,
                      "all_frozen_sampling_views_retained": all(r["same_frozen_sampling_view_retained"] for r in rows)})
    return {"schema": "EITS_SCNN_DEV_COVERAGE_COMPARISON_1", "status": "DEV_DEMO_PROFILE",
            "profile_sha256": profile_sha256(profile), "views": views,
            "unconfigured_views": profile["unconfigured_views"],
            "frozen_padding_declaration": frozen["letterbox"],
            "development_padding_declaration": profile["preprocess"]["padding"],
            "preprocessing_equivalence_qualified": False,
            "measured_object_coverage": False, "quality_qualified": False,
            "whole_frame_fov_is_not_zoom_or_quality_equivalence": True}
