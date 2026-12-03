"""Owned FP32 head snapshots for the M1HC1 development consumer.

Contract: data_models M1HC1 [269948:280883], SHA256
1e6e1bfc3dbccae1f42f401b15f0d3bbada6b9b8083aabb958400669482bfbe7;
M1HC1-A [280883:281918], SHA256
cd6da1d765491548c5480d23ff762651cdc57471478d2cad8af4a36957d6fd69.

The caller owns both tensor storages exclusively throughout capture. This
function does not establish atomicity against concurrent writes or attach
model/frame provenance. The returned immutable bytes outlive mutable tensors.
The 921600-byte output bound is a payload bound, not a peak-memory or timing
claim. Nonfinite values are copied unchanged for the decoder's disposition.
"""

import sys

import torch


_VEHICLE_SHAPE = (1, 8, 48, 80)
_RIDER_SHAPE = (1, 13, 96, 160)


def _check_metadata(tensor, suffix, shape):
    # Native descriptors and unbound methods bypass instance attributes.
    if torch.Tensor.dtype.__get__(tensor, torch.Tensor) is not torch.float32:
        raise ValueError("DTYPE_" + suffix)
    if torch.Tensor.device.__get__(tensor, torch.Tensor).type != "cpu":
        raise ValueError("DEVICE_" + suffix)
    if torch.Tensor.layout.__get__(tensor, torch.Tensor) is not torch.strided:
        raise ValueError("LAYOUT_" + suffix)
    if tuple(torch.Tensor.shape.__get__(tensor, torch.Tensor)) != shape:
        raise ValueError("SHAPE_" + suffix)
    if torch.Tensor.requires_grad.__get__(tensor, torch.Tensor) is not False:
        raise ValueError("GRAD_" + suffix)
    if (torch.Tensor.is_conj(tensor) is not False or
            torch.Tensor.is_neg(tensor) is not False):
        raise ValueError("VIEW_" + suffix)
    if torch.Tensor.is_contiguous(tensor) is not True:
        raise ValueError("CONTIGUITY_" + suffix)


def capture_coarse_head_payloads(vehicle_tensor, rider_tensor, /) -> tuple[bytes, bytes]:
    """Capture exact batch-one C-contiguous CPU FP32 heads, without repair.

    Both exact tensor classes are admitted before any tensor attributes are
    accessed. Both complete metadata checks precede either byte copy. No
    device/dtype/layout/gradient/view conversion is performed; unsupported
    inputs fail with bounded literal codes. Unexpected exceptions propagate.

    torch.Tensor.numpy uses its default force=False and shares storage only
    transiently. Each ndarray.tobytes(order="C") makes one independent bytes
    copy: vehicle 122880 bytes, then rider 798720 bytes. No finite scan, scalar
    conversion or contextual identity inference occurs here.
    """
    if type(vehicle_tensor) is not torch.Tensor:
        raise TypeError("TYPE_VEHICLE")
    if type(rider_tensor) is not torch.Tensor:
        raise TypeError("TYPE_RIDER")
    if sys.byteorder != "little":
        raise ValueError("BYTEORDER")
    _check_metadata(vehicle_tensor, "VEHICLE", _VEHICLE_SHAPE)
    _check_metadata(rider_tensor, "RIDER", _RIDER_SHAPE)
    vehicle_payload = torch.Tensor.numpy(vehicle_tensor).tobytes(order="C")
    rider_payload = torch.Tensor.numpy(rider_tensor).tobytes(order="C")
    return vehicle_payload, rider_payload
