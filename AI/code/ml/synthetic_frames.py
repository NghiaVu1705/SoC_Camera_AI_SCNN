"""Bounded, deterministic RGB8 synthetic sources for the Package 3 HOST demo.

The fixture reader accepts only the declared generator's byte stream, verified
by regeneration. It is not a media decoder, camera adapter, or data loader.
No clock, filename-derived identity, persistent state, or learned value enters
the generator. Accepted Package 1/2 artifacts remain read-only.
"""
from __future__ import annotations

from dataclasses import dataclass
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import struct

import numpy as np


ROOT = Path(__file__).resolve().parents[2]
DEFAULT_DEMO_CONFIG_PATH = ROOT / "configs/dev/host_demo_v1.json"
DEMO_CONFIG_FILE_SHA256 = "673da992e87ec2f56a9aecdb0f66d896247c48ee2168f4d16e23b3d9c179a0da"
DEMO_CONFIG_SHA256 = "373a42a167d90a19f26c572fc5787a295a5206823b97f9465e9acfb696fe92b6"
SCHEMA = "EITS_SYNTHETIC_RGB8_FRAME_1"
GENERATOR = "LCG32_RGB8_MSB_V1"
MAGIC = b"EITSSYN3"
MAX_WIDTH = 1024
MAX_HEIGHT = 1024
MAX_PAYLOAD_BYTES = 3 * MAX_WIDTH * MAX_HEIGHT
MAX_HEADER_BYTES = 8192
CANONICALIZATION = {
    "algorithm": "SHA-256",
    "serialization": "Python json.dumps(sort_keys=True,separators=(',',':'),ensure_ascii=True,allow_nan=False).encode('ascii')",
    "scope": "Entire object including this canonicalization declaration; no self-digest field",
}
FRAME_DIFFERENCES = {
    "predecessor": "No synthetic RGB8 source-file contract existed in Package 1/2",
    "new_contract": True,
    "changes": ["Explicit LCG32 recipe produces HWC RGB8 bytes without media access",
                "Caller supplies source/frame/epoch identity; filenames carry no identity",
                "Fixture reader verifies bytes by deterministic regeneration"],
    "unchanged": ["Package 1/2 graph, numeric metadata, admission and oracle sources"],
    "not_claimed": ["Real imagery", "Learned model quality", "Calibration", "Realtime or board qualification"],
}


class SourceError(ValueError):
    """A source frame or its declared identity failed admission."""

    def __init__(self, code: str):
        self.code = code
        super().__init__(code)


def canonical_bytes(value) -> bytes:
    try:
        return json.dumps(value, sort_keys=True, separators=(",", ":"),
                          ensure_ascii=True, allow_nan=False).encode("ascii")
    except (ValueError, TypeError, OverflowError) as exc:
        raise SourceError("SOURCE_JSON") from exc


def canonical_sha256(value) -> str:
    return hashlib.sha256(canonical_bytes(value)).hexdigest()


def _decimal(value, maximum, *, nonzero=False):
    if (type(value) is not str or len(value) > 20 or
            re.fullmatch(r"0|[1-9][0-9]*", value) is None):
        raise SourceError("SOURCE_IDENTITY")
    number = int(value)
    if number > maximum or (nonzero and number == 0):
        raise SourceError("SOURCE_IDENTITY")
    return value


def _identity(source_id, frame_id, epoch):
    if type(source_id) is not str or re.fullmatch(r"[a-z][a-z0-9_-]{0,63}", source_id) is None:
        raise SourceError("SOURCE_IDENTITY")
    return {"source_id": source_id,
            "frame_id": _decimal(frame_id, (1 << 64) - 1),
            "epoch": _decimal(epoch, (1 << 32) - 1, nonzero=True)}


def _recipe(*, source_id, frame_id, epoch, seed, width, height):
    identity = _identity(source_id, frame_id, epoch)
    if type(seed) is not int or not 0 <= seed <= 0xffffffff:
        raise SourceError("SOURCE_SEED")
    if (type(width) is not int or type(height) is not int or
            not 1 <= width <= MAX_WIDTH or not 1 <= height <= MAX_HEIGHT):
        raise SourceError("SOURCE_DIMENSIONS")
    return {"schema": SCHEMA, "version": 1, "scope": "DEV_DEMO_SYNTHETIC_ONLY",
            "canonicalization": dict(CANONICALIZATION),
            "differences_from_predecessor": FRAME_DIFFERENCES,
            "generator": {"id": GENERATOR, "seed": seed,
                          "recurrence": "state=(1664525*state+1013904223) modulo 2^32; emit (state>>24) for each byte",
                          "initial_state": "seed", "iteration_order": "y,x,R then G then B"},
            "identity": identity, "width": width, "height": height,
            "channels": 3, "dtype": "U8", "layout": "HWC", "channel_order": "RGB",
            "payload_bytes": width * height * 3}


def _generate_payload(seed, length):
    state = seed
    data = bytearray(length)
    for index in range(length):
        state = (1664525 * state + 1013904223) & 0xffffffff
        data[index] = state >> 24
    return bytes(data)


@dataclass(frozen=True)
class SyntheticFrame:
    source_id: str
    frame_id: str
    epoch: str
    width: int
    height: int
    seed: int
    payload: bytes
    recipe_sha256: str

    @property
    def identity(self):
        return {"source_id": self.source_id, "frame_id": self.frame_id, "epoch": self.epoch}

    @property
    def recipe(self):
        # JSON round-trip owns all nested declarations returned to callers.
        return json.loads(canonical_bytes(_recipe(source_id=self.source_id,
            frame_id=self.frame_id, epoch=self.epoch, seed=self.seed,
            width=self.width, height=self.height)))

    def pixels(self):
        validate_frame(self)
        return np.frombuffer(self.payload, dtype=np.uint8).reshape(self.height, self.width, 3).copy()


def generate_frame(*, source_id, frame_id, epoch, seed, width, height):
    recipe = _recipe(source_id=source_id, frame_id=frame_id, epoch=epoch,
                     seed=seed, width=width, height=height)
    return SyntheticFrame(source_id, frame_id, epoch, width, height, seed,
        _generate_payload(seed, recipe["payload_bytes"]), canonical_sha256(recipe))


def validate_frame(frame, expected_identity=None):
    if type(frame) is not SyntheticFrame:
        raise SourceError("SOURCE_FRAME_TYPE")
    recipe = _recipe(source_id=frame.source_id, frame_id=frame.frame_id, epoch=frame.epoch,
                     seed=frame.seed, width=frame.width, height=frame.height)
    if expected_identity is not None:
        if type(expected_identity) is not dict or set(expected_identity) != {"source_id", "frame_id", "epoch"}:
            raise SourceError("SOURCE_EXPECTED_IDENTITY")
        expected = _identity(**expected_identity)
        if expected != frame.identity:
            raise SourceError("SOURCE_IDENTITY_MISMATCH")
    if type(frame.payload) is not bytes or len(frame.payload) != recipe["payload_bytes"]:
        raise SourceError("SOURCE_PAYLOAD_LENGTH")
    if type(frame.recipe_sha256) is not str or frame.recipe_sha256 != canonical_sha256(recipe):
        raise SourceError("SOURCE_RECIPE_IDENTITY")
    if frame.payload != _generate_payload(frame.seed, len(frame.payload)):
        raise SourceError("SOURCE_NOT_GENERATED_SYNTHETIC")
    return frame


def write_fixture(path, frame):
    """Create one new fixture file; never overwrite an existing path."""
    validate_frame(frame)
    header = canonical_bytes(frame.recipe)
    if len(header) > MAX_HEADER_BYTES:
        raise SourceError("SOURCE_HEADER_SIZE")
    with Path(path).open("xb") as stream:
        stream.write(MAGIC + struct.pack("<I", len(header)) + header + frame.payload)


def _unique_object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise SourceError("SOURCE_JSON_DUPLICATE_KEY")
        result[key] = value
    return result


def read_fixture(path, expected_identity=None):
    """Read the synthetic format only; bound reads before parsing or allocating."""
    try:
        descriptor = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError as exc:
        raise SourceError("SOURCE_FIXTURE_PATH") from exc
    with os.fdopen(descriptor, "rb") as stream:
        if not stat.S_ISREG(os.fstat(stream.fileno()).st_mode):
            raise SourceError("SOURCE_FIXTURE_PATH")
        prefix = stream.read(12)
        if len(prefix) != 12 or prefix[:8] != MAGIC:
            raise SourceError("SOURCE_FIXTURE_MAGIC")
        header_length = struct.unpack("<I", prefix[8:])[0]
        if not 1 <= header_length <= MAX_HEADER_BYTES:
            raise SourceError("SOURCE_HEADER_SIZE")
        header_bytes = stream.read(header_length)
        if len(header_bytes) != header_length:
            raise SourceError("SOURCE_HEADER_LENGTH")
        try:
            header = json.loads(header_bytes.decode("ascii"), object_pairs_hook=_unique_object)
        except (UnicodeError, ValueError, TypeError) as exc:
            if isinstance(exc, SourceError):
                raise
            raise SourceError("SOURCE_JSON") from exc
        if type(header) is not dict:
            raise SourceError("SOURCE_SCHEMA")
        try:
            recipe = _recipe(**header["identity"], seed=header["generator"]["seed"],
                             width=header["width"], height=header["height"])
        except (KeyError, TypeError) as exc:
            raise SourceError("SOURCE_SCHEMA") from exc
        if header_bytes != canonical_bytes(recipe):
            raise SourceError("SOURCE_RECIPE_SCHEMA")
        payload = stream.read(recipe["payload_bytes"] + 1)
        if len(payload) != recipe["payload_bytes"]:
            raise SourceError("SOURCE_PAYLOAD_LENGTH")
    frame = SyntheticFrame(**recipe["identity"], width=recipe["width"], height=recipe["height"],
                           seed=recipe["generator"]["seed"], payload=payload,
                           recipe_sha256=canonical_sha256(recipe))
    return validate_frame(frame, expected_identity)


def load_demo_config(path=DEFAULT_DEMO_CONFIG_PATH):
    raw = Path(path).read_bytes()
    if len(raw) > 65536 or hashlib.sha256(raw).hexdigest() != DEMO_CONFIG_FILE_SHA256:
        raise SourceError("DEMO_CONFIG_FILE_IDENTITY")
    try:
        config = json.loads(raw, object_pairs_hook=_unique_object)
    except (ValueError, TypeError) as exc:
        raise SourceError("DEMO_CONFIG_JSON") from exc
    if (type(config) is not dict or config.get("schema") != "EITS_HOST_SYNTHETIC_DEMO_1" or
            canonical_sha256(config) != DEMO_CONFIG_SHA256 or
            config.get("canonicalization") != CANONICALIZATION):
        raise SourceError("DEMO_CONFIG_IDENTITY")
    return config
