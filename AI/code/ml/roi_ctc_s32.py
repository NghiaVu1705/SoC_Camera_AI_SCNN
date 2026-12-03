"""Integer CTC and full-width S32 codecs for declared synthetic common units.

This mathematical primitive does not admit a numeric package or certify common
units. The Package2 adapter must first validate its separate, explicitly
synthetic common-unit profile. Package1 raw per-channel scores with VALUE_UNSET
real scales remain NUMERIC_OPEN, even if this primitive can rank their integers.

The independent algorithm authority is the unchanged firmware roi_result.c
rank_ocr_plane/decode_ocr and roi_result.h, designated by the Owner for Package2.
Class indices break ties in ascending order. No clipping, requantization,
probabilities, confidence threshold or floating-point arithmetic occurs here.
Transport supports ONLY full-width signed32 little-endian words, CHW[36,1,40].
Pixel preprocessing is DECLARED_NOT_EXECUTED and belongs to Package3.
"""
from __future__ import annotations

from dataclasses import dataclass

import numpy as np


OCR_ALPHABET = "0123456789ABCDEFGHIJKLMNOPQRSTUVXYZ"
OCR_BLANK = 35
OCR_CLASSES = 36
OCR_STEPS = 40
OCR_SHAPE_CHW = (OCR_CLASSES, 1, OCR_STEPS)
OCR_BYTE_COUNT = OCR_CLASSES * OCR_STEPS * 4
HELMET_SHAPE_CHW = (3, 1, 1)
S32_MIN = -2147483648
S32_MAX = 2147483647

# Same bit values as roi_result.h:164–168. ALL_READ belongs to the reader's
# completed-acquisition lifecycle and is deliberately never set by this core.
TOP_TIE = 0x01
ALL_READ = 0x02
EMPTY_TEXT = 0x04
ROW_FITS_EVENT_FIELD = 0x08
EVENT_FIELD_OVERFLOW = 0x10


@dataclass(frozen=True, slots=True)
class CtcS32Result:
    """Owned immutable decisions; raw margins are not calibrated confidence."""

    text: str
    winners: tuple[int, ...]
    maxima: tuple[int, ...]
    runner_up: tuple[int, ...]
    margins: tuple[int, ...]
    tie_mask: int
    flags: int
    minimum_raw_margin: int
    previous_before: tuple[int, ...]
    emitted: tuple[bool, ...]


@dataclass(frozen=True, slots=True)
class HelmetS32Result:
    """Class0 present,1 absent,2 unverifiable; no calibrated confidence."""

    helmet_class: int
    maximum: int
    runner_up: int
    minimum_raw_margin: int
    flags: int

    @property
    def class_index(self) -> int:
        return self.helmet_class


def _admit_scores(scores: np.ndarray, *, shape=OCR_SHAPE_CHW) -> np.ndarray:
    if type(scores) is not np.ndarray:
        raise TypeError("CTC_SCORES_ARRAY_TYPE")
    if scores.dtype.kind not in "iu" or scores.dtype.itemsize > 8:
        raise TypeError("CTC_SCORES_INTEGER_DTYPE")
    if scores.shape != shape:
        # An empty frame is rejected explicitly; it is not an all-blank frame.
        raise ValueError("CTC_SCORES_SHAPE")
    # Snapshot before range admission, so subsequent caller writes cannot enter
    # the serialized result after its values have already been checked.
    owned = scores.copy(order="C")
    # Python ints avoid unsigned comparison/coercion overflow before conversion.
    if int(owned.min()) < S32_MIN or int(owned.max()) > S32_MAX:
        raise ValueError("CTC_SCORES_S32_RANGE")
    return owned


def ctc_words_to_le(scores: np.ndarray) -> bytes:
    """Admit every element before serializing owned CHW S32 LE bytes."""
    owned = _admit_scores(scores)
    return owned.astype(np.dtype("<i4"), copy=True).tobytes(order="C")


def ctc_words_from_le(payload: bytes) -> np.ndarray:
    """Read exactly 1440 signed32 LE words into immutable owned CHW storage.

    Signed decoding applies to the complete four-byte word: FF FF FF FF is -1,
    00 00 00 80 is S32_MIN. A one-byte FF packet is rejected, never inferred as
    S8 and silently widened. Narrow transports are not part of this schema.
    """
    if type(payload) is not bytes:
        raise TypeError("CTC_PAYLOAD_BYTES_TYPE")
    if len(payload) != OCR_BYTE_COUNT:
        raise ValueError("CTC_PAYLOAD_BYTE_COUNT")
    # bytes() may reuse immutable input, which is safe: no mutable alias exists.
    return np.frombuffer(bytes(payload), dtype=np.dtype("<i4")).reshape(OCR_SHAPE_CHW)


def decode_ctc_s32(scores: np.ndarray) -> CtcS32Result:
    """Greedy CTC over declared common-unit synthetic S32 scores.

    Admission and an immutable snapshot precede any decisions. Ranking uses
    independent Python lexicographic sorting: descending score, ascending class
    index. This agrees with the C oracle's ascending scan/strict-greater update,
    without importing or copying its ranking implementation. Returned traces
    allow parity checks at every timestep, including blank/repeat decisions.
    """
    values = ctc_words_from_le(ctc_words_to_le(scores))
    winners, maxima, runner_up, margins = [], [], [], []
    previous_before, emitted, characters = [], [], []
    tie_mask = 0
    previous = OCR_BLANK
    for timestep in range(OCR_STEPS):
        ranking = sorted(((-int(values[channel, 0, timestep]), channel)
                          for channel in range(OCR_CLASSES)))
        maximum, winner = -ranking[0][0], ranking[0][1]
        second = -ranking[1][0]
        if maximum == second:
            tie_mask |= 1 << timestep
        emit = winner != OCR_BLANK and winner != previous
        winners.append(winner)
        maxima.append(maximum)
        runner_up.append(second)
        margins.append(maximum - second)
        previous_before.append(previous)
        emitted.append(emit)
        if emit:
            characters.append(OCR_ALPHABET[winner])
        # Blank resets the previous symbol too: A, blank, A emits AA.
        previous = winner
    text = "".join(characters)
    flags = TOP_TIE if tie_mask else 0
    if not text:
        flags |= EMPTY_TEXT
    flags |= ROW_FITS_EVENT_FIELD if len(text) <= 23 else EVENT_FIELD_OVERFLOW
    return CtcS32Result(text, tuple(winners), tuple(maxima), tuple(runner_up),
                        tuple(margins), tie_mask, flags, min(margins),
                        tuple(previous_before), tuple(emitted))


def decode_ctc_s32_le(payload: bytes) -> CtcS32Result:
    """Full-width LE transport entry; the adapter still owns numeric admission."""
    return decode_ctc_s32(ctc_words_from_le(payload))


def decode_helmet_s32(scores: np.ndarray) -> HelmetS32Result:
    """Rank declared common-unit synthetic CHW[3,1,1] without clipping.

    Authority: unchanged roi_result.c:540–558 and EitsHelmetClass in
    firmware/include/eits/runtime.h. As for CTC, package/common-unit admission
    belongs to the adapter, not this integer comparator. ALL_READ is a separate
    reader flag; the helmet algorithm itself sets only TOP_TIE when applicable.
    """
    values = _admit_scores(scores, shape=HELMET_SHAPE_CHW)
    ranking = sorted((-int(values[channel, 0, 0]), channel) for channel in range(3))
    maximum, winner, second = -ranking[0][0], ranking[0][1], -ranking[1][0]
    return HelmetS32Result(winner, maximum, second, maximum - second,
                           TOP_TIE if maximum == second else 0)
