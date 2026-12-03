"""Read-only COCO subset adapter; original annotations are never modified.

Only official supplied boxes are mapped. Crowd regions suppress background
supervision. COCO category IDs are validated by name; a bus is never a truck.
This adapter does not admit local annotation queues or infer label quality.
"""
from __future__ import annotations

import hashlib
from pathlib import Path

import numpy as np
from PIL import Image
import torch

from .tinycnn_data import letterbox_geometry
from .tinycnn_student_targets import encode_targets


EXPECTED_CATEGORIES = {1: 'person', 3: 'car', 4: 'motorcycle', 8: 'truck'}
TO_STUDENT = {4: 0, 3: 1, 8: 2, 1: 3}


def sha256(path):
    digest = hashlib.sha256()
    with Path(path).open('rb') as stream:
        for block in iter(lambda: stream.read(1 << 20), b''):
            digest.update(block)
    return digest.hexdigest()


class CocoStudentSubset:
    def __init__(self, manifest, media_root):
        self.manifest = manifest
        self.media_root = Path(media_root).resolve()
        categories = {int(c['id']): c['name'] for c in manifest['categories']}
        if len(categories) != len(manifest['categories']):
            raise ValueError('duplicate category ID')
        if any(categories.get(k) != v for k,v in EXPECTED_CATEGORIES.items()):
            raise ValueError('COCO category identity mismatch')
        self.images = {int(x['id']): x for x in manifest['images']}
        if len(self.images) != len(manifest['images']):
            raise ValueError('duplicate image ID')
        self.annotations = {k: [] for k in self.images}
        seen = set()
        for ann in manifest['annotations']:
            if ann['id'] in seen or int(ann['image_id']) not in self.images:
                raise ValueError('duplicate annotation or unknown image identity')
            seen.add(ann['id'])
            if int(ann['category_id']) in TO_STUDENT or ann.get('iscrowd',0) or ann.get('ignore',0):
                self.annotations[int(ann['image_id'])].append(ann)

    def load(self, image_id):
        row = self.images[int(image_id)]
        if row['split'] not in ('train','dev'):
            raise ValueError('only admitted train/dev subset is accepted')
        if Path(row['file_name']).name != row['file_name']:
            raise ValueError('media filename must be a basename')
        path = (self.media_root / row['split'] / row['file_name']).resolve()
        if not path.is_relative_to(self.media_root) or not row.get('sha256'):
            raise ValueError('media escape or missing frozen digest')
        if sha256(path) != row['sha256']:
            raise ValueError('frozen media hash mismatch')
        with Image.open(path) as opened:
            if opened.size != (row['width'],row['height']) or opened.getexif().get(274,1) != 1:
                raise ValueError('COCO dimension/orientation mismatch')
            image = opened.convert('RGB')
        width,height = image.size
        (sx,sy),(left,top),rect = letterbox_geometry(width,height)
        canvas = Image.new('RGB',(640,384),(114,114,114))
        canvas.paste(image.resize((rect[2]-left,rect[3]-top),Image.Resampling.BILINEAR),(left,top))
        boxes,labels,ignores,ignore_labels,training_ignores = [],[],[],[],[]
        clipping = 0
        for ann in self.annotations[int(image_id)]:
            if any(ann.get(flag,0) not in (0,1) for flag in ('iscrowd','ignore')):
                raise ValueError('invalid original annotation flags')
            native = np.asarray(ann['bbox'],np.float64)
            if native.shape != (4,) or not np.isfinite(native).all() or (native[2:] <= 0).any():
                raise ValueError('invalid original COCO bbox')
            x,y,w,h = native
            original = np.array([x,y,x+w,y+h])
            clipped = np.clip(original,[0,0,0,0],[width,height,width,height])
            if (clipped[2:] <= clipped[:2]).any():
                raise ValueError('bbox outside image')
            clipping += int(not np.array_equal(original,clipped))
            transformed = clipped * [sx,sy,sx,sy] + [left,top,left,top]
            label = TO_STUDENT.get(int(ann['category_id']))
            if ann.get('iscrowd',0) or ann.get('ignore',0):
                training_ignores.append(transformed)
                if label is not None:
                    ignores.append(transformed); ignore_labels.append(label)
            elif label is not None:
                boxes.append(transformed); labels.append(label)
        boxes = np.asarray(boxes,np.float32).reshape(-1,4)
        ignores = np.asarray(ignores,np.float32).reshape(-1,4)
        # The complete declaration is limited to the four selected COCO
        # categories under the supplied benchmark convention, never local QA.
        target = encode_targets(boxes,np.asarray(labels,np.int64),valid_rect=rect,
                                complete_classes=(True,)*4,ignore_boxes=training_ignores)
        return {'image':torch.from_numpy(np.array(canvas).transpose(2,0,1).copy()).float()/255.,
                'target':target, 'boxes':boxes,'labels':np.asarray(labels,np.int64),
                'ignore_boxes':ignores,'ignore_labels':np.asarray(ignore_labels,np.int64),
                'image_id':int(image_id),'valid_rect':rect,'clipped_native_boxes':clipping,
                'training_ignore_regions':len(training_ignores),
                'coverage':'supplied_COCO_four_categories_with_crowd_ignored'}


def complete_detection_counts(predictions, samples, *, iou_threshold=.5, score_threshold=.05):
    """Greedy class-aware counts on supplied complete-category annotations.

    Duplicates are false positives; predictions overlapping same-class crowd
    by >=IoU threshold in prediction-area coverage are ignored, not credited.
    This fixed operating-point metric is not COCO AP or site independence.
    """
    if len(predictions) != len(samples) or not 0 < iou_threshold <= 1 or not 0 <= score_threshold <= 1:
        raise ValueError('invalid metric inputs')
    counts = np.zeros((4,4),np.int64)  # TP FP FN crowd-ignored
    for pred,sample in zip(predictions,samples):
        if sample.get('coverage') != 'supplied_COCO_four_categories_with_crowd_ignored':
            raise ValueError('precision requires explicit complete-category coverage')
        def validate(boxes,labels,name):
            if (not isinstance(boxes,np.ndarray) or not isinstance(labels,np.ndarray)
                    or boxes.ndim != 2 or boxes.shape[1:] != (4,) or labels.shape != (len(boxes),)
                    or labels.dtype.kind not in 'iu' or not np.isfinite(boxes).all()
                    or np.any(labels < 0) or np.any(labels > 3)
                    or np.any(boxes[:,2:] <= boxes[:,:2])):
                raise ValueError(f'{name}: invalid boxes or class identity')
        validate(pred['boxes'],pred['labels'],'predictions')
        validate(sample['boxes'],sample['labels'],'ground truth')
        validate(sample['ignore_boxes'],sample['ignore_labels'],'crowd')
        scores = pred['scores']
        if (not isinstance(scores,np.ndarray) or scores.shape != (len(pred['boxes']),)
                or not np.isfinite(scores).all() or np.any(scores < 0) or np.any(scores > 1)):
            raise ValueError('invalid prediction scores')
        for cls in range(4):
            gt = sample['boxes'][sample['labels']==cls]
            ignore = sample['ignore_boxes'][sample['ignore_labels']==cls]
            available = np.ones(len(gt),bool)
            order = np.argsort(-pred['scores'],kind='stable')
            for idx in order:
                if pred['labels'][idx] != cls or pred['scores'][idx] < score_threshold:
                    continue
                box = pred['boxes'][idx]
                area = float(np.maximum(box[2:]-box[:2],0).prod())
                overlap = np.maximum(np.minimum(gt[:,2:],box[2:])-np.maximum(gt[:,:2],box[:2]),0).prod(1)
                union = np.maximum(gt[:,2:]-gt[:,:2],0).prod(1)+area-overlap
                iou = overlap/np.maximum(union,1e-12)
                iou[~available] = -1
                best = int(iou.argmax()) if len(iou) else -1
                if best >= 0 and iou[best] >= iou_threshold:
                    available[best] = False; counts[cls,0] += 1
                else:
                    inter = np.maximum(np.minimum(ignore[:,2:],box[2:])-np.maximum(ignore[:,:2],box[:2]),0).prod(1)
                    if len(inter) and float((inter/max(area,1e-12)).max()) >= iou_threshold:
                        counts[cls,3] += 1
                    else:
                        counts[cls,1] += 1
            counts[cls,2] += int(available.sum())
    def record(row):
        tp,fp,fn,ignored = map(int,row)
        return {'tp':tp,'fp':fp,'fn':fn,'crowd_ignored':ignored,
                'precision':tp/(tp+fp) if tp+fp else None,
                'recall':tp/(tp+fn) if tp+fn else None,
                'f1':2*tp/(2*tp+fp+fn) if 2*tp+fp+fn else None}
    return {'iou_threshold':iou_threshold,'score_threshold':score_threshold,
            'overall':record(counts.sum(0)),
            'per_class':{name:record(counts[i]) for i,name in enumerate(('motorcycle','car','truck','person'))},
            'coco_AP':None,'scope':'fixed operating point on supplied COCO categories; not local scene accuracy'}
