"""Every coarse dev graph a ``perception_coarse`` weights file can belong to, and one model builder for all of them.

``perception_coarse_dev_v1`` (the task default), the Direction A graph ``perception_coarse_dev_v2`` (``coarse_graph_v2``)
and the PM1-budgeted Direction A graphs ``perception_coarse_dev_a90`` / ``perception_coarse_dev_a95``
(``coarse_graph_pm1``). The command lines (train, evaluate, tracking, demo) take their ``--graph`` choices from here.
``coarse_graph_v2.COARSE_GRAPH_IDS`` and ``coarse_graph_v2.build_graph_model`` keep covering v1 and v2 only.
"""
from __future__ import annotations

from typing import TYPE_CHECKING

from .coarse_graph_pm1 import GRAPH_IDS as PM1_GRAPH_IDS, build_pm1_model
from .coarse_graph_v2 import BASE_GRAPH_ID, GRAPH_ID as V2_GRAPH_ID, TASK, build_coarse_v2_model

if TYPE_CHECKING:
    from software.training.dev_model import DevGraphModel

COARSE_GRAPH_IDS = (BASE_GRAPH_ID, V2_GRAPH_ID, *PM1_GRAPH_IDS)
# graphs with residual blocks: trained from scratch, their residual branches start near identity (apply_residual_init)
RESIDUAL_GRAPH_IDS = (V2_GRAPH_ID, *PM1_GRAPH_IDS)


def build_graph_model(graph_id: str, *, for_training: bool = False, seed: int | None = None) -> DevGraphModel:
    """Model of any dev graph id. v1 and the other tasks' graphs through ``build_dev_model`` (``for_training`` and
    ``seed`` do not apply: their construction is exactly what it was); v2 and the PM1 graphs through their modules."""
    if graph_id == V2_GRAPH_ID:
        return build_coarse_v2_model(for_training=for_training, seed=seed)
    if graph_id in PM1_GRAPH_IDS:
        return build_pm1_model(graph_id, for_training=for_training, seed=seed)
    from software.training.dev_model import build_dev_model
    return build_dev_model(graph_id)


__all__ = ["COARSE_GRAPH_IDS", "RESIDUAL_GRAPH_IDS", "TASK", "build_graph_model"]
