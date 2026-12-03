"""Bounded training-only KD steps; the student's inference graph is unchanged."""
from __future__ import annotations
import copy
import json
import math
from itertools import islice
import torch
from software.ml.tinycnn_student_targets import student_loss
from software.ml.tinycnn_student_training import _batch, _integer, _model_device


def train_distillation_steps(model, batches, optimizer, *, max_steps, device,
                             kd_loss_fn=None, class_weight=0., attention_weight=0.):
    """Each batch is (images, GT targets, cached training-only supervision).

    No teacher inference or semantic-file writing occurs here. On failure the
    current update's parameters, BN buffers and optimizer tensors roll back.
    With both weights zero, the original supervised graph/loss is used exactly.
    """
    _integer(max_steps, 'max_steps')
    device = _model_device(model, device)
    if any(not math.isfinite(w) or w < 0 for w in (class_weight, attention_weight)):
        raise ValueError('KD weights must be finite nonnegative')
    use_kd = bool(class_weight or attention_weight)
    if use_kd and not callable(kd_loss_fn):
        raise ValueError('KD requires an explicit loss function')
    wanted = {id(p) for p in model.parameters() if p.requires_grad}
    supplied = [p for g in optimizer.param_groups for p in g['params']]
    if not wanted or len(wanted) != len(supplied) or {id(p) for p in supplied} != wanted:
        raise ValueError('Optimizer must reference student parameters exactly once')
    modes = [(m, m.training) for m in model.modules()]
    records, consumed = [], 0
    try:
        model.train()
        for index, batch in enumerate(islice(iter(batches), max_steps)):
            if len(batch) != 3:
                raise ValueError('images, targets and teacher supervision required')
            images, targets, supervised = _batch(batch[:2])
            consumed += 1
            if not supervised:
                records.append({'batch':index,'updated':False,'reason':'unknown_only'})
                continue
            saved_model = copy.deepcopy(model.state_dict())
            saved_optimizer = copy.deepcopy(optimizer.state_dict())
            try:
                optimizer.zero_grad(set_to_none=True)
                if use_kd:
                    heads, features = model(images.to(device), return_features=True)
                    kd = kd_loss_fn(heads, features, targets, batch[2])
                    cls_kd, att_kd = kd['class_kd'], kd['attention_kd']
                else:
                    heads = model(images.to(device))
                    cls_kd = att_kd = heads[4].sum() * 0
                    kd = {'diagnostics':{}}
                gt = student_loss(heads, targets)
                total = gt['total'] + class_weight * cls_kd + attention_weight * att_kd
                values = {'total':total,'supervised':gt['total'],'class':gt['class'],
                          'box':gt['box'],'quality':gt['quality'],
                          'class_kd':cls_kd,'attention_kd':att_kd}
                if any(not isinstance(v,torch.Tensor) or v.ndim != 0 or not bool(torch.isfinite(v))
                       for v in values.values()):
                    raise FloatingPointError('Nonfinite/nonscalar GT or KD loss')
                diagnostics = copy.deepcopy(kd['diagnostics'])
                if not isinstance(diagnostics, dict):
                    raise ValueError('KD diagnostics must be a JSON object')
                json.dumps(diagnostics, allow_nan=False)
                record = {'batch':index,'updated':True,
                          'loss':{k:float(v.detach()) for k,v in values.items()},
                          'kd_diagnostics':diagnostics}
                total.backward()
                for name,p in model.named_parameters():
                    if p.requires_grad and (p.grad is None or not bool(torch.isfinite(p.grad).all())):
                        raise FloatingPointError('Missing/nonfinite gradient: '+name)
                optimizer.step()
                _model_device(model, device)
                for state in optimizer.state.values():
                    for v in state.values():
                        if isinstance(v,torch.Tensor) and v.is_floating_point() and not bool(torch.isfinite(v).all()):
                            raise FloatingPointError('Nonfinite optimizer state')
            except Exception:
                model.load_state_dict(saved_model, strict=True)
                optimizer.load_state_dict(saved_optimizer)
                optimizer.zero_grad(set_to_none=True)
                raise
            records.append(record)
        if not consumed:
            raise ValueError('batches is empty; no training was performed')
    finally:
        for m,mode in modes:
            m.training = mode
    updated = [r for r in records if r['updated']]
    return {'steps_completed':len(updated),'batches_consumed':consumed,'records':records,
            'loss_mean':{k:math.fsum(r['loss'][k] for r in updated)/len(updated)
                         for k in updated[0]['loss']} if updated else {}}
