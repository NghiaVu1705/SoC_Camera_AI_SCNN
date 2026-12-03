"""HOST W8A8 integer reference for the separate TinyCNN student.

Convolution uses integer products and widened exact sums checked against S32.
Hidden tensors are S8; heads retain S32 accumulators and per-channel scales.
Floating point is used only for calibration, input quantization and converting
the final head units for the HOST decoder. This is not FPGA implementation or
production export. ADD aligns both inputs using separate RNE, then saturates.
"""
from __future__ import annotations

import copy
import json
import math
import os
from pathlib import Path
import tempfile

import numpy as np


def _s32(value: np.ndarray, name: str) -> np.ndarray:
    value = np.asarray(value)
    if value.dtype.kind not in 'iu' or (value.size and
            (value.min() < -(1 << 31) or value.max() > (1 << 31) - 1)):
        raise ValueError(f'{name}: expected S32 values')
    return value.astype(np.int64)


def rne_multiply(value, multiplier, shift):
    """Exact S32*U24 / 2**shift, ties-to-even, wide result before clamp."""
    value = _s32(np.asarray(value), 'requant input')
    m, s = np.asarray(multiplier), np.asarray(shift)
    if m.dtype.kind not in 'iu' or s.dtype.kind not in 'iu':
        raise ValueError('integer multiplier and shift required')
    if np.any(m < 0) or np.any(m >= 1 << 24) or np.any(s < 0) or np.any(s > 55):
        raise ValueError('requant coefficient out of contract')
    product = value * m.astype(np.int64)
    divisor = np.left_shift(np.int64(1), s.astype(np.int64))
    mag = np.abs(product)
    quotient, remainder = np.divmod(mag, divisor)
    increment = (s > 0) & ((remainder > divisor // 2) |
                          ((remainder == divisor // 2) & ((quotient & 1) != 0)))
    rounded = quotient + increment.astype(np.int64)
    return np.where(product < 0, -rounded, rounded)


def fixed_ratio(ratio):
    """Approximate positive scale ratios with U24 multiplier and shift 0..55."""
    a = np.asarray(ratio, dtype=np.float64)
    if not np.isfinite(a).all() or np.any(a <= 0):
        raise ValueError('finite positive ratios required')
    multipliers, shifts, errors = [], [], []
    for r in a.ravel():
        s = min(55, max(0, 23 - math.floor(math.log2(float(r)))))
        m = round(float(r) * (1 << s))
        while m >= 1 << 24 and s:
            s -= 1
            m = round(float(r) * (1 << s))
        if not 0 < m < 1 << 24:
            raise ValueError('scale ratio cannot be represented')
        error = abs(m / (1 << s) / float(r) - 1)
        if error > 1e-5:
            raise ValueError('requant scale approximation exceeds tolerance')
        multipliers.append(m); shifts.append(s); errors.append(error)
    return (np.array(multipliers, np.int64).reshape(a.shape),
            np.array(shifts, np.int64).reshape(a.shape),
            np.array(errors, np.float64).reshape(a.shape))


def conv_integer(x, weight, bias, *, stride=1, padding=0, groups=1, tile_rows=16):
    """Integer convolution; row tiling bounds the im2col temporary.

    int64 is an overflow-detection implementation detail, not a claim that
    target hardware has int64 MACs. Each complete dot+bias must fit S32.
    """
    x, weight = np.asarray(x), np.asarray(weight)
    if x.dtype != np.int8 or weight.dtype != np.int8 or x.ndim != 4 or weight.ndim != 4:
        raise ValueError('NCHW input and OIHW weights must be int8')
    n, ci, h, w = x.shape
    co, cig, kh, kw = weight.shape
    if (type(groups) is not int or groups <= 0 or ci % groups or co % groups or
            cig != ci // groups or kh != kw or kh not in (1, 3) or
            stride not in (1, 2) or padding not in (0, 1) or tile_rows <= 0):
        raise ValueError('unsupported convolution geometry')
    bias = _s32(np.asarray(bias), 'bias')
    if bias.shape != (co,):
        raise ValueError('bias shape mismatch')
    padded = np.pad(x, ((0, 0), (0, 0), (padding, padding), (padding, padding)))
    if padded.shape[-2] < kh or padded.shape[-1] < kw:
        raise ValueError('kernel larger than padded input')
    windows = np.lib.stride_tricks.sliding_window_view(padded, (kh, kw), axis=(2, 3))
    windows = windows[:, :, ::stride, ::stride, :, :]
    ho, wo = windows.shape[2:4]
    result = np.empty((n, co, ho, wo), np.int32)
    cog = co // groups
    for group in range(groups):
        wg = weight[group*cog:(group+1)*cog].reshape(cog, -1).astype(np.int64)
        for y in range(0, ho, tile_rows):
            patch = windows[:, group*cig:(group+1)*cig, y:y+tile_rows]
            rows = patch.shape[2]
            columns = patch.transpose(0, 2, 3, 1, 4, 5).reshape(-1, cig*kh*kw).astype(np.int64)
            out = columns @ wg.T + bias[group*cog:(group+1)*cog]
            _s32(out, 'convolution accumulator')
            result[:, group*cog:(group+1)*cog, y:y+rows] = out.reshape(n, rows, wo, cog).transpose(0, 3, 1, 2)
    return result


def calibrate_and_pack(model, samples, *, provenance):
    """Build a development package; samples must explicitly be train/synthetic.

    Caller must freeze sample identity before inspecting quantized dev results.
    Metadata declaration alone does not prove dataset admission/independence.
    """
    import torch
    if not isinstance(provenance, dict) or provenance.get('split') not in ('train', 'synthetic'):
        raise ValueError('calibration must use declared train or synthetic samples')
    fused = model.fused_copy().cpu().eval()
    graph = copy.deepcopy(fused.graph_spec())
    maxima = {}
    count = 0
    with torch.no_grad():
        for sample in samples:
            sample = sample.detach().cpu()
            if sample.ndim != 4 or sample.shape[1] != 3 or not torch.isfinite(sample).all():
                raise ValueError('invalid calibration input')
            if sample.min() < 0 or sample.max() > 1:
                raise ValueError('RGB input must be normalized to [0,1]')
            _, features = fused(sample, return_features=True)
            for name, tensor in features.items():
                if not torch.isfinite(tensor).all():
                    raise ValueError('nonfinite calibration activation')
                maxima[name] = max(maxima.get(name, 0.), float(tensor.abs().max()))
            count += sample.shape[0]
    if count == 0:
        raise ValueError('empty calibration set')
    scales = {'input': 1. / 127.}
    arrays = {}
    rows = []
    for row in graph:
        row = copy.deepcopy(row)
        name, op, inputs = row['id'], row['op'], row['inputs']
        if op == 'conv2d':
            conv = fused.get_submodule(row.get('weight_module', row['module_name']))
            weights = conv.weight.detach().numpy().astype(np.float64)
            bias = conv.bias.detach().numpy().astype(np.float64)
            ws = np.maximum(np.max(np.abs(weights), axis=(1, 2, 3)) / 127., 1e-12)
            qw = np.clip(np.rint(weights / ws[:, None, None, None]), -127, 127).astype(np.int8)
            sb = np.rint(bias / (scales[inputs[0]] * ws))
            if not np.isfinite(sb).all() or np.any(sb < -(1<<31)) or np.any(sb > (1<<31)-1):
                raise ValueError('quantized bias exceeds S32')
            arrays[name+'.weight'] = qw
            arrays[name+'.bias'] = sb.astype(np.int32)
            row['weight_scale'] = ws.tolist()
            row['input_scale'] = scales[inputs[0]]
            row['padding'] = list(conv.padding)
            is_head = name in ('head2', 'head3')
            row['head_s32'] = is_head
            if is_head:
                row['output_scale'] = (scales[inputs[0]] * ws).tolist()
            else:
                scales[name] = max(maxima[name] / 127., 1e-8)
                m, s, err = fixed_ratio(scales[inputs[0]] * ws / scales[name])
                row.update(output_scale=scales[name], multiplier=m.tolist(), shift=s.tolist(),
                           ratio_max_relative_error=float(err.max()))
        elif op == 'nearest_upsample2x':
            scales[name] = scales[inputs[0]]
            row['output_scale'] = scales[name]
        elif op == 'add':
            scales[name] = max(maxima[name] / 127., 1e-8)
            coeff = []
            for inp in inputs:
                m, s, err = fixed_ratio(scales[inp] / scales[name])
                coeff.append({'multiplier': int(m), 'shift': int(s), 'relative_error': float(err)})
            row.update(coefficients=coeff, output_scale=scales[name])
        else:
            raise ValueError(f'unsupported graph op {op}')
        rows.append(row)
    return {'metadata': {'schema': 'EITS_TINY_STUDENT_HOST_W8A8_1', 'variant': fused.variant,
                         'input_chw': graph[0]['input_chw'],
                         'input_scale': 1./127., 'calibration_count': count,
                         'provenance': copy.deepcopy(provenance), 'maxima': maxima,
                         'graph': rows, 'board_qualified': False, 'production_export': False,
                         'execution': 'integer convolution/RNE/add, S8 hidden, S32 heads; HOST reference'},
            'arrays': arrays}


def quantize_input(x):
    x = np.asarray(x)
    if x.ndim != 4 or x.shape[1] != 3 or not np.isfinite(x).all() or np.any(x < 0) or np.any(x > 1):
        raise ValueError('expected finite NCHW RGB floats in [0,1]')
    return np.rint(x * 127.).astype(np.int8)


def run_integer(package, x, *, return_features=False):
    """Execute integer graph; report saturation; only final heads dequantize."""
    if np.asarray(x).dtype != np.int8 or np.asarray(x).ndim != 4:
        raise ValueError('run_integer requires quantized int8 NCHW input')
    if 'input_chw' in package['metadata'] and list(x.shape[1:]) != package['metadata']['input_chw']:
        raise ValueError('package input shape mismatch')
    tensors = {'input': np.asarray(x)}
    outputs, stats = {}, {}
    for row in package['metadata']['graph']:
        name, op, inputs = row['id'], row['op'], row['inputs']
        if 'input_chw' in row and list(tensors[inputs[0]].shape[1:]) != row['input_chw']:
            raise ValueError(f'{name}: declared input shape mismatch')
        if op == 'conv2d':
            stride = row['stride']
            stride = stride[0] if isinstance(stride, (list, tuple)) else stride
            out = conv_integer(tensors[inputs[0]], package['arrays'][name+'.weight'],
                               package['arrays'][name+'.bias'], stride=stride,
                               padding=row['padding'][0], groups=row['groups'])
            if list(out.shape[1:]) != row['output_chw']:
                raise ValueError(f'{name}: declared output shape mismatch')
            if row['head_s32']:
                tensors[name] = out
                scale = np.array(row['output_scale'])[None, :, None, None]
                outputs[4 if name == 'head2' else 8] = (out.astype(np.float64) * scale).astype(np.float32)
                stats[name] = {'values': out.size, 'dtype': 'int32', 'saturated': 0}
                continue
            out = rne_multiply(out, np.array(row['multiplier'])[None, :, None, None],
                               np.array(row['shift'])[None, :, None, None])
            lower = 0 if row['activation'] == 'relu' else -128
        elif op == 'nearest_upsample2x':
            tensors[name] = np.repeat(np.repeat(tensors[inputs[0]], 2, axis=2), 2, axis=3)
            if list(tensors[name].shape[1:]) != row['output_chw']:
                raise ValueError(f'{name}: declared output shape mismatch')
            stats[name] = {'values': tensors[name].size, 'dtype': 'int8', 'saturated': 0}
            continue
        elif op == 'add':
            if len(inputs) != 2 or len(row['coefficients']) != 2 or tensors[inputs[0]].shape != tensors[inputs[1]].shape:
                raise ValueError('ADD requires two exactly aligned tensors')
            parts = [rne_multiply(tensors[inp], c['multiplier'], c['shift'])
                     for inp, c in zip(inputs, row['coefficients'])]
            out = _s32(parts[0] + parts[1], 'ADD aligned sum')
            if 'output_chw' in row and list(out.shape[1:]) != row['output_chw']:
                raise ValueError(f'{name}: declared output shape mismatch')
            lower = -128
        else:
            raise ValueError('unsupported graph operation')
        stats[name] = {'values': out.size, 'dtype': 'int8',
                       'saturated': int(np.sum(((out < -128) & (lower == -128)) | (out > 127))),
                       'relu_suppressed': int(np.sum(out < 0)) if lower == 0 else 0}
        tensors[name] = np.clip(out, lower, 127).astype(np.int8)
    return (outputs, stats, tensors) if return_features else (outputs, stats)


def save_package(package, prefix):
    """Publish exclusive NPZ then JSON commit marker; roll back failed publish."""
    prefix = Path(prefix)
    meta, arrays = prefix.with_suffix('.json'), prefix.with_suffix('.npz')
    if meta.exists() or arrays.exists():
        raise FileExistsError(str(prefix))
    serialized = (json.dumps(package['metadata'], ensure_ascii=False, indent=2, allow_nan=False)+'\n').encode('utf-8')
    if any(np.asarray(v).dtype.hasobject for v in package['arrays'].values()):
        raise ValueError('object arrays are not portable')
    prefix.parent.mkdir(parents=True, exist_ok=True)
    temporary = []
    published_arrays = False
    try:
        for payload in (None, serialized):
            with tempfile.NamedTemporaryFile(dir=prefix.parent, prefix='.student-', delete=False) as f:
                temporary.append(Path(f.name))
                if payload is None:
                    np.savez_compressed(f, **package['arrays'])
                else:
                    f.write(payload)
                f.flush(); os.fsync(f.fileno())
        os.link(temporary[0], arrays)
        published_arrays = True
        os.link(temporary[1], meta)
    except BaseException:
        if published_arrays:
            arrays.unlink()
        raise
    finally:
        for path in temporary:
            path.unlink(missing_ok=True)


def load_package(prefix):
    prefix = Path(prefix)
    metadata = json.loads(prefix.with_suffix('.json').read_text())
    if metadata.get('schema') != 'EITS_TINY_STUDENT_HOST_W8A8_1':
        raise ValueError('unsupported package schema')
    with np.load(prefix.with_suffix('.npz'), allow_pickle=False) as archive:
        arrays = {k: archive[k] for k in archive.files}
    return {'metadata': metadata, 'arrays': arrays}
