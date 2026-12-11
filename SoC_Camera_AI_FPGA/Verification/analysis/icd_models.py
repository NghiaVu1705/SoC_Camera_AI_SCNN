"""icd_models.py - bit-exact reference models used by the ICD cross-check.

The models are parameterised so that the same function evaluates the *Spec* parameters, the
parameters *extracted from the RTL* and the behaviour of the *firmware function* (compiled on
the host); equality of the three results is what the CRC checks report.
"""
import sys
import zlib

sys.dont_write_bytecode = True


def crc_bitwise(bits, width, poly, init, xorout=0):
    """Non-reflected CRC over an iterable of bits, first bit first (RTL eits_p10_crc8_120 style)."""
    mask = (1 << width) - 1
    c = init & mask
    top = 1 << (width - 1)
    for b in bits:
        fb = bool(c & top) ^ bool(b)
        c = (c << 1) & mask
        if fb:
            c ^= poly
    return (c ^ xorout) & mask


def crc8_bytes(data, poly=0x07, init=0xFF):
    return crc_bitwise(_bits_of(data), 8, poly, init)


def crc16_bytes(data, poly=0x1021, init=0xFFFF):
    return crc_bitwise(_bits_of(data), 16, poly, init)


def crc32_ieee(data):
    return zlib.crc32(bytes(data)) & 0xFFFFFFFF


def _bits_of(data):
    for byte in bytes(data):
        for i in range(7, -1, -1):
            yield (byte >> i) & 1


def desc_crc(desc128, hi=127, lo=8, poly=0x07, init=0xFF, width=8, msb_first=True):
    """CRC of descriptor bits [hi:lo], bit hi first when msb_first (Spec D.1 note 1)."""
    rng = range(hi, lo - 1, -1) if msb_first else range(lo, hi + 1)
    return crc_bitwise(((desc128 >> i) & 1 for i in rng), width, poly, init)


def le_int(raw):
    return int.from_bytes(bytes(raw), "little")


def bits(value, msb, lsb):
    return (value >> lsb) & ((1 << (msb - lsb + 1)) - 1)
