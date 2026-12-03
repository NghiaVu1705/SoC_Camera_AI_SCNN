"""Train-only threshold selection for already decoded student predictions.

This helper performs no inference, file access, label writes or quality
qualification. The caller must verify the supplied image IDs against the frozen
training manifest: a digest and a declared split cannot independently prove
membership. Threshold selection cannot recover candidates removed by decoding.
"""
from __future__ import annotations

from fractions import Fraction
import re

import numpy as np

from .tinycnn_student_coco import complete_detection_counts


THRESHOLD_GRID = (.0001, .0002, .0005, .001, .002, .005,
                  .01, .02, .05, .1, .2, .5)
IOU_THRESHOLD = .5


def _train_provenance(samples, provenance):
    if not isinstance(provenance, dict) or provenance.get('split') != 'train':
        raise ValueError('threshold selection requires explicit train-only provenance')
    digest = provenance.get('manifest_sha256')
    if not isinstance(digest, str) or re.fullmatch(r'[0-9a-fA-F]{64}', digest) is None:
        raise ValueError('manifest_sha256 must be a SHA-256 hexadecimal digest')
    image_ids = provenance.get('image_ids')
    if (not isinstance(image_ids, list) or len(image_ids) != len(samples)
            or any(type(value) is not int or value < 0 for value in image_ids)
            or len(set(image_ids)) != len(image_ids)):
        raise ValueError('image_ids must be unique integer IDs aligned with train samples')
    for sample, identity in zip(samples, image_ids):
        if not isinstance(sample, dict):
            raise ValueError('each sample must provide its training image identity')
        if sample.get('split', 'train') != 'train':
            raise ValueError('dev/test/non-train samples cannot select a threshold')
        if type(sample.get('image_id')) is not int or sample['image_id'] != identity:
            raise ValueError('sample image_id does not match train provenance order')
    return {'split': 'train', 'manifest_sha256': digest.lower(), 'image_ids': list(image_ids)}


def calibrate_score_threshold(predictions, samples, *, provenance):
    """Maximize aggregate F1 at IoU .5 over the fixed grid, ties upward.

    ``samples`` have the complete-category COCO adapter contract, including
    ``image_id``, ``coverage``, boxes/labels and same-class crowd regions.
    ``predictions`` are already decoded boxes/scores/labels, in matching order.
    Inputs are not mutated. The result is JSON-native; precision and F1 remain
    diagnostics on training data rather than independent quality evidence.

    ``provenance`` requires ``split='train'``, ``manifest_sha256`` and a unique
    ordered ``image_ids`` list. Any explicit non-train sample split is rejected.
    An all-empty-GT set is rejected because it cannot calibrate positive recall.
    """
    if (not isinstance(predictions, (list, tuple)) or not isinstance(samples, (list, tuple))
            or not samples or len(predictions) != len(samples)):
        raise ValueError('nonempty aligned decoded predictions and train samples are required')
    pinned = _train_provenance(samples, provenance)
    for prediction in predictions:
        scores = prediction.get('scores') if isinstance(prediction, dict) else None
        if not isinstance(scores, np.ndarray) or scores.dtype.kind not in 'fiu':
            raise ValueError('decoded prediction scores must be a real numeric NumPy array')
    grid_results = []
    best, best_key = None, None
    for threshold in THRESHOLD_GRID:
        # Reuse the complete-category validator and matching/crowd semantics.
        metrics = complete_detection_counts(predictions, samples,
                                            iou_threshold=IOU_THRESHOLD,
                                            score_threshold=threshold)
        overall = metrics['overall']
        if overall['tp'] + overall['fn'] == 0:
            raise ValueError('at least one non-crowd ground-truth object is required')
        row = {'threshold': threshold, 'metrics': metrics}
        grid_results.append(row)
        # Compare rational F1 exactly; rounding cannot change the tie policy.
        key = (Fraction(2 * overall['tp'],
                        2 * overall['tp'] + overall['fp'] + overall['fn']), threshold)
        if best_key is None or key > best_key:
            best, best_key = row, key
    selected = best['metrics']
    return {
        'schema': 'EITS_STUDENT_TRAIN_THRESHOLD_1',
        'threshold': best['threshold'],
        'provenance': pinned,
        'selection': {'objective': 'aggregate_f1', 'tie_break': 'higher_threshold',
                      'iou_threshold': IOU_THRESHOLD, 'grid': list(THRESHOLD_GRID)},
        'train_counts': {'images': len(samples),
                         'ground_truth_boxes': selected['overall']['tp'] + selected['overall']['fn'],
                         'decoded_predictions': sum(len(p['scores']) for p in predictions),
                         **selected['overall']},
        'selected_metrics': selected,
        'grid_results': grid_results,
        'overfitting_caveat': (
            'The threshold maximizes F1 on training annotations and may overfit. '
            'Training metrics are not independent test or local-scene quality evidence. '
            'Freeze this threshold before any dev evaluation; do not retune from dev/test. '
            'Decoder score filtering, NMS and caps already applied remain in effect; '
            'discarded predictions cannot be recovered here.'),
        'provenance_caveat': (
            'Split declarations and ordered image IDs are validated; the caller must '
            'verify actual training membership against the frozen manifest digest.'),
        'quality_qualified': False,
        'independent_test': False,
        'production_ready': False,
    }
