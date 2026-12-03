"""Frozen, pinned official YOLOX-s teacher for the bounded HOST KD campaign.

The original architecture files remain byte-for-byte vendored. Imports and
two decoder device casts are adapted in memory for optional dependencies/MPS. This is
not the official evaluation preprocessing: inputs are the student's existing
PIL/center-letterboxed 384x640 canvas. Padding is restored to 114, RGB becomes
BGR in [0,255], with no second resize, mean/std normalization, NMS or threshold.
Outputs are ephemeral tensors, never annotations or a prediction cache.
"""
from __future__ import annotations

import ast
import hashlib
import logging
from pathlib import Path
import sys
import types
from typing import Any

import torch
from torch import nn


SOURCE_COMMIT = "419778480ab6ec0590e5d3831b3afb3b46ab2aa3"
CHECKPOINT_SHA256 = "f55ded7181e1b0c13285c56e7790b8f0e8f8db590fe4edb37f0b7f345c913a30"
CLASS_ORDER = ("motorcycle", "car", "truck", "person")
COCO_CLASS_INDICES = (3, 2, 7, 0)
STRIDES = (8, 16, 32)
CANVAS_HW = (384, 640)
SOURCE_SHA256 = {
    "yolox/models/yolox.py": "3b88f3b19e27232ab5442b4d2c53b20d3f1e40f6f093871d6742e694368f6da0",
    "yolox/models/yolo_pafpn.py": "8571af557f6caacda61e54813be4be2d73c4a0889e1f876ec5586057eb2eebde",
    "yolox/models/yolo_head.py": "9fcdcf859b91c587d11926c0a8e3e423abdaa53504eb8ad2a17379ee405378bd",
    "yolox/models/darknet.py": "368c9db45166e863691cf7460b314d047928f90e8744c492a673b6eff9b809f3",
    "yolox/models/network_blocks.py": "f490240a674799f1b548ac4ca571c7f3e59d4e75efee8ebeb1e24e6e4e10d2a4",
    "yolox/models/losses.py": "7fa685fb4653bab69d5880c3f749edeb8a4cabfe71fadf0acc5151c2eaa75702",
    "yolox/utils/boxes.py": "65d8341d67ec35d65f4a73ba8480ce536a8bb38f4b4088f99db82bc812ec9bcb",
    "yolox/utils/compat.py": "a8f0dec9e0566cf0a09a211bc08ce47bc7abd6dd75d239ee85d8c0c5fe3e07ce",
    "yolox/data/datasets/coco_classes.py": "b38193c481a73f1f674cedab9e551b15b39b1a7aaed3e09e16505362cc54ad51",
    "yolox/exp/yolox_base.py": "780b1bb12c5d8627ab4c102cf382e67be4d1395869f43b392ef73591711ad790",
    "exps/default/yolox_s.py": "f184ccc218142ef8a65edade911f45235c3330dae7f874a8593e9e6877bb9549",
    "yolox/data/data_augment.py": "f99b0b1568dafde0acd99f0a1e27a33644885349834d55a9dc632fe691ee352d",
    "LICENSE": "0ec3668d3274bcf29e8a29e9576d5a2cd96fc78d3c5bec4387355a796e5d9088",
}


def _verify(path: Path, expected: str) -> None:
    digest = hashlib.sha256()
    with path.open("rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != expected:
        raise ValueError(f"Pinned teacher SHA-256 mismatch: {path}")


class _ImportAdapter(ast.NodeTransformer):
    """Two import substitutions only; no architecture/forward AST changes."""

    def visit_ImportFrom(self, node: ast.ImportFrom) -> ast.ImportFrom:
        if node.module == "loguru" and node.level == 0:
            return ast.copy_location(ast.ImportFrom(module="logging_adapter", names=node.names, level=2), node)
        if node.module == "yolox.utils" and node.level == 0:
            return ast.copy_location(ast.ImportFrom(module="utils", names=node.names, level=2), node)
        return node


class _DecodeDeviceAdapter(ast.NodeTransformer):
    """Keep upstream decode math, fixing legacy .type(string) on modern MPS.

    Only the two CPU-built grid/stride casts in decode_outputs are changed.
    torch.mps.FloatTensor is not accepted by Tensor.type in torch 2.8. Using
    outputs.device/dtype has the original intended CPU/CUDA/MPS semantics.
    """

    def visit_FunctionDef(self, node: ast.FunctionDef) -> ast.FunctionDef:
        if node.name != "decode_outputs":
            return node
        count = 0
        for child in ast.walk(node):
            if (isinstance(child, ast.Call) and isinstance(child.func, ast.Attribute)
                    and child.func.attr == "type" and len(child.args) == 1
                    and isinstance(child.args[0], ast.Name) and child.args[0].id == "dtype"):
                child.func.attr = "to"
                child.args = []
                child.keywords = [
                    ast.keyword(arg="device", value=ast.Attribute(value=ast.Name(id="outputs", ctx=ast.Load()), attr="device", ctx=ast.Load())),
                    ast.keyword(arg="dtype", value=ast.Attribute(value=ast.Name(id="outputs", ctx=ast.Load()), attr="dtype", ctx=ast.Load())),
                ]
                count += 1
        if count != 2:
            raise ValueError("Expected exactly two official decode grid/stride type casts")
        return node


def _official_model(vendor: Path) -> nn.Module:
    """Load exact upstream classes without executing optional package imports."""
    for relative, expected in SOURCE_SHA256.items():
        _verify(vendor / relative, expected)
    # No global yolox/loguru replacement or sys.path edit. Reuse only our pinned
    # private namespace; all source hashes above are checked on every load.
    prefix = "_eits_yolox_" + SOURCE_COMMIT
    if prefix + ".models.yolox" not in sys.modules:
        package = types.ModuleType(prefix)
        package.__path__ = []
        sys.modules[prefix] = package
        models = types.ModuleType(prefix + ".models")
        models.__path__ = []
        sys.modules[models.__name__] = models
        log_module = types.ModuleType(prefix + ".logging_adapter")
        log_module.logger = logging.getLogger(prefix)
        sys.modules[log_module.__name__] = log_module

        utils = types.ModuleType(prefix + ".utils")
        # Official compatibility helper has only a torch dependency.
        compat_path = vendor / "yolox/utils/compat.py"
        exec(compile(compat_path.read_bytes(), str(compat_path), "exec"), utils.__dict__)
        # Training-only bboxes_iou is copied as its unmodified AST definition;
        # executing all boxes.py would import torchvision solely for NMS.
        boxes_path = vendor / "yolox/utils/boxes.py"
        iou_nodes = [n for n in ast.parse(boxes_path.read_bytes()).body
                     if isinstance(n, ast.FunctionDef) and n.name == "bboxes_iou"]
        if len(iou_nodes) != 1:
            raise ValueError("Expected exactly one official bboxes_iou")
        exec(compile(ast.Module(body=iou_nodes, type_ignores=[]), str(boxes_path), "exec"), utils.__dict__)
        sys.modules[utils.__name__] = utils
        for name in ("network_blocks", "darknet", "losses", "yolo_pafpn", "yolo_head", "yolox"):
            full_name = prefix + ".models." + name
            path = vendor / "yolox/models" / (name + ".py")
            module = types.ModuleType(full_name)
            module.__file__ = str(path)
            module.__package__ = prefix + ".models"
            sys.modules[full_name] = module
            tree = _ImportAdapter().visit(ast.parse(path.read_bytes()))
            if name == "yolo_head":
                tree = _DecodeDeviceAdapter().visit(tree)
            tree = ast.fix_missing_locations(tree)
            exec(compile(tree, str(path), "exec"), module.__dict__)

    # Same exact construction and BatchNorm settings as upstream Exp.get_model,
    # with depth/width from exps/default/yolox_s.py. Checkpoint supplies biases.
    backbone_type = sys.modules[prefix + ".models.yolo_pafpn"].YOLOPAFPN
    head_type = sys.modules[prefix + ".models.yolo_head"].YOLOXHead
    model_type = sys.modules[prefix + ".models.yolox"].YOLOX
    model = model_type(backbone_type(0.33, 0.5, in_channels=[256, 512, 1024], act="silu"),
                       head_type(80, 0.5, in_channels=[256, 512, 1024], act="silu"))
    for layer in model.modules():
        if isinstance(layer, nn.BatchNorm2d):
            layer.eps = 1e-3
            layer.momentum = 0.03
    return model


def preprocess_teacher(images: torch.Tensor, valid_rects: Any) -> torch.Tensor:
    """Restore padding then RGB->BGR*255, preserving materialized geometry.

    valid_rects is one integer [x1,y1,x2,y2) rectangle per image, in canvas
    coordinates. It is mandatory: the student loader may have zero padding.
    """
    if images.ndim != 4 or images.shape[1:] != (3, *CANVAS_HW) or images.shape[0] < 1:
        raise ValueError("Teacher expects nonempty NCHW RGB canvas 384x640")
    if not images.is_floating_point() or not bool(torch.isfinite(images).all()):
        raise ValueError("Teacher input must be finite floating-point RGB")
    if bool((images < 0).any()) or bool((images > 1).any()):
        raise ValueError("Teacher RGB input must be in [0,1]")
    if valid_rects is None:
        raise ValueError("valid_rects is required to restore teacher padding")
    rects = torch.as_tensor(valid_rects).detach().cpu()
    if rects.shape != (images.shape[0], 4) or not bool(torch.isfinite(rects).all()):
        raise ValueError("valid_rects must have shape [N,4] and finite values")
    if bool((rects != rects.round()).any()):
        raise ValueError("valid_rects must contain integer canvas coordinates")
    converted = images.detach()[:, (2, 1, 0)].float().contiguous() * 255.0
    for index, rect in enumerate(rects.tolist()):
        x1, y1, x2, y2 = map(int, rect)
        if not (0 <= x1 < x2 <= CANVAS_HW[1] and 0 <= y1 < y2 <= CANVAS_HW[0]):
            raise ValueError("valid_rects falls outside the nonempty canvas")
        converted[index, :, :y1, :] = 114.0
        converted[index, :, y2:, :] = 114.0
        converted[index, :, y1:y2, :x1] = 114.0
        converted[index, :, y1:y2, x2:] = 114.0
    return converted


class FrozenTeacher(nn.Module):
    """Official pinned YOLOX-s; always frozen/eval, with ephemeral dense output.

    FrozenTeacher(teacher_dir=..., device='cpu' or 'mps')
    forward(images, valid_rects) returns boxes [N,5040,4] un-clipped XYXY,
    probs [N,5040,4] independent sigmoid probabilities (not a softmax),
    objectness [N,5040], features {8: [N,128,48,80]}, and level_slices.
    Row order: stride8 then16 then32, row-major y/x within each level.
    A four-class detection score is objectness * probs; neither tensor is
    thresholded here. Features are the official stride8 head stem output.
    """

    def __init__(self, teacher_dir: str | Path, device: str | torch.device = "cpu"):
        super().__init__()
        root = Path(teacher_dir).resolve()
        checkpoint = root / "yolox_s.pth"
        _verify(checkpoint, CHECKPOINT_SHA256)
        self.model = _official_model(root / "vendor")
        state = torch.load(checkpoint, map_location="cpu", weights_only=True)
        if not isinstance(state, dict) or not isinstance(state.get("model"), dict):
            raise ValueError("Official checkpoint must contain a model state dictionary")
        self.model.load_state_dict(state["model"], strict=True)
        del state
        self.model.requires_grad_(False)
        self.model.to(device=device, dtype=torch.float32)
        self.teacher_dir = root
        self.eval()

    def train(self, mode: bool = True):
        if mode:
            raise ValueError("FrozenTeacher cannot enter training mode")
        return super().train(False)

    def requires_grad_(self, requires_grad: bool = True):
        if requires_grad:
            raise ValueError("FrozenTeacher cannot enable gradients")
        return super().requires_grad_(False)

    @torch.no_grad()
    def forward(self, images: torch.Tensor, valid_rects: Any) -> dict[str, Any]:
        self.model.eval()
        self.model.requires_grad_(False)
        converted = preprocess_teacher(images, valid_rects)
        parameter = next(self.model.parameters())
        if converted.device != parameter.device:
            raise ValueError("Teacher and input must be on the same device")
        features = {}

        def capture(_module, _args, output):
            features[8] = output.detach()

        handle = self.model.head.stems[0].register_forward_hook(capture)
        try:
            raw = self.model(converted)
        finally:
            handle.remove()
        locations = sum((CANVAS_HW[0] // s) * (CANVAS_HW[1] // s) for s in STRIDES)
        if raw.shape != (images.shape[0], locations, 85) or not bool(torch.isfinite(raw).all()):
            raise ValueError("Unexpected/nonfinite official YOLOX dense output")
        if 8 not in features or features[8].shape != (images.shape[0], 128, 48, 80):
            raise ValueError("Unexpected official YOLOX-s stride8 stem feature shape")
        xy, half_wh = raw[..., :2], raw[..., 2:4] * 0.5
        boxes = torch.cat((xy - half_wh, xy + half_wh), dim=-1)
        classes80 = raw[..., 5:]
        probs = classes80[..., list(COCO_CLASS_INDICES)]
        level_slices, offset = {}, 0
        for stride in STRIDES:
            count = (CANVAS_HW[0] // stride) * (CANVAS_HW[1] // stride)
            level_slices[stride] = (offset, offset + count)
            offset += count
        return {"boxes": boxes.detach(), "probs": probs.detach(),
                "objectness": raw[..., 4].detach(), "features": features,
                "class_probabilities80": classes80.detach(),
                "class_ids80": classes80.argmax(dim=-1).detach(),
                "class_max80": classes80.amax(dim=-1).detach(),
                "level_slices": level_slices}
