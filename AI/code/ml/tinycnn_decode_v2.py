"""Partial-label dense decoding without an untrained spatial-peak predicate."""
import numpy as np
from .tinycnn_detection_metrics import classwise_nms


def decode_v2(raw, objectness=None, *, stride=4, topk=300, nms_iou=.5, valid_rects=None):
    """Class conditional scores optionally multiplied by experimental PU score.

    No score threshold or 3x3 max-pool. Top K candidates before classwise NMS,
    fixed across experiments. Unmatched proposals remain unknown, not FP.
    """
    raw = np.asarray(raw, dtype=np.float32)
    if raw.ndim != 5 or raw.shape[1:3] != (4,5) or not np.isfinite(raw).all():
        raise ValueError('Expected finite [N,4,5,H,W] raw output')
    n, _, _, height, width = raw.shape
    if not isinstance(topk,int) or topk <= 0 or stride not in (4,8):
        raise ValueError('Invalid fixed decoder contract')
    if objectness is not None:
        objectness = np.asarray(objectness,dtype=np.float32).reshape(n,1,height,width)
        if not np.isfinite(objectness).all(): raise ValueError('Nonfinite objectness')
    if valid_rects is None: valid_rects = [(0,0,width*stride,height*stride)]*n
    result = []
    for batch in range(n):
        logits = raw[batch,:,0]
        prob = np.exp(logits - logits.max(axis=0,keepdims=True))
        prob /= prob.sum(axis=0,keepdims=True)
        if objectness is not None:
            prob *= 1/(1+np.exp(-np.clip(objectness[batch],-80,80)))
        left,top,right,bottom = valid_rects[batch]
        ygrid,xgrid = np.mgrid[:height,:width]
        valid = ((xgrid+.5)*stride>=left)&((xgrid+.5)*stride<right)&((ygrid+.5)*stride>=top)&((ygrid+.5)*stride<bottom)
        indices = np.flatnonzero(np.broadcast_to(valid,(4,height,width)).ravel())
        order = indices[np.argsort(-prob.ravel()[indices],kind='stable')[:topk]]
        cls,y,x = np.unravel_index(order,prob.shape)
        geometry = raw[batch,cls,1:,y,x]
        center = (1/(1+np.exp(-np.clip(geometry[:,:2],-80,80)))+np.stack([x,y],1))*stride
        wh = np.exp(np.clip(geometry[:,2:],-6,6))*stride
        boxes = np.concatenate([center-wh/2,center+wh/2],1)
        boxes[:,[0,2]] = boxes[:,[0,2]].clip(left,right)
        boxes[:,[1,3]] = boxes[:,[1,3]].clip(top,bottom)
        keep = (boxes[:,2]>boxes[:,0])&(boxes[:,3]>boxes[:,1])
        boxes,scores,labels = boxes[keep],prob.ravel()[order][keep],cls[keep]
        keep = classwise_nms(boxes,scores,labels,nms_iou)
        result.append({'boxes':boxes[keep],'scores':scores[keep],'labels':labels[keep]})
    return result
