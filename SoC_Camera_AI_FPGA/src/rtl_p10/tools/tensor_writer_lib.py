#!/usr/bin/env python3
"""tensor_writer_lib.py - shared helpers of the tensor writer / head writer vector tools.

Block TW (RTL Plan P12-06, Verification Plan VM-13 / VM-17, contract S3.4 / S3.5 / S5.5, Spec D.8).
Python 3.9, standard library only.  Everything here is an INDEPENDENT re-statement of the contract
formulas (tile grid S5.1, DDR address S5.5, head record Spec D.8); it is validated against the package
generators by tensor_writer_gen.py (selfcheck) and against the golden tensors, never against the RTL.

    beats_of(addr, n)                32-byte beats touched by n bytes at byte address addr
    tile_grid(kind, H, W)            [(ty, tx, th, tw)] raster order, tiles of the output plane
    s8_segments(...)                 write segments (address, length) of one command
    head_payload(...) / head_record(...) / parse_record(...)   head record v2 + zlib CRC-32
    hex_lines(values, bits)          '$readmemh' text
"""
import os
import struct
import sys
import zlib

sys.dont_write_bytecode = True

HEAP_BASE = 0x10000000          # tensor heap (CR-P0-06)
RING_BASE = 0x10300000          # output ring (Spec D.5)
MAGIC = 0x45484452              # head record magic (u32 little endian)
HEAD_VERSION = 2
DTYPE_S32 = 1
FLAG_LAST = 1
FLAG_FIRST = 2
MAX_PAYLOAD = 6144

HERE = os.path.dirname(os.path.abspath(__file__))
FPGA = os.path.normpath(os.path.join(HERE, "..", "..", ".."))


def beats_of(addr, n):
    """Number of 32-byte beats touched by n >= 1 bytes starting at byte address addr."""
    return ((addr + n - 1) >> 5) - (addr >> 5) + 1


def prefix_mask(live):
    return (1 << live) - 1


def groups_of(channels):
    return (channels + 11) // 12


def tile_grid(kind, H, W):
    """Contract S5.1: th_max = 1 for OCR else 8, tw_max = 16; tile (iy, ix): ty = iy*th_max, tx = 16*ix,
    th = min(th_max, H-ty), tw = min(16, W-tx).  Returns [(ty, tx, th, tw)] in raster order."""
    th_max = 1 if kind == "OCR" else 8
    out = []
    for ty in range(0, H, th_max):
        for tx in range(0, W, 16):
            out.append((ty, tx, min(th_max, H - ty), min(16, W - tx)))
    return out


def s8_segments(base, C, H, W, g, ty, tx, th, tw):
    """DDR write segments of one S8 command: for lane l (channel c = 12g + l, l < live) and row yy the tw
    bytes at DST(c, ty+yy, tx) = base + c*H*W + (ty+yy)*W + tx.  Returns [(addr, tw)]."""
    live = min(12, C - 12 * g)
    segs = []
    for l in range(live):
        c = 12 * g + l
        for yy in range(th):
            segs.append((base + c * H * W + (ty + yy) * W + tx, tw))
    return segs


def pad32(n):
    return (n + 31) & ~31


def crc32(data):
    return zlib.crc32(bytes(data)) & 0xFFFFFFFF


def head_payload(tensor_words, C, H, W, g, ty, tx, th, tw):
    """Payload bytes of one head command (before padding): pixels in raster order inside the tile, lanes
    0..lanes-1 inside a pixel, every element an S32 little endian word.  tensor_words is the flat CHW list
    of signed ints of the whole head tensor."""
    lanes = min(12, C - 12 * g)
    out = bytearray()
    for p in range(th * tw):
        yy, x = divmod(p, tw)
        for l in range(lanes):
            c = 12 * g + l
            v = tensor_words[(c * H + ty + yy) * W + tx + x]
            out += struct.pack("<i", v)
    return bytes(out)


_REC = struct.Struct("<IBBBBIBBHHHIHHI")


def head_record(model, frame_id, node, group, flags, C, H, W, byte_len, ty, tx, padded_payload):
    """32-byte head record v2 (Spec D.8); crc32 over the padded payload."""
    return _REC.pack(MAGIC, HEAD_VERSION, model, DTYPE_S32, flags, frame_id, node, group, C, H, W,
                     byte_len, ty, tx, crc32(padded_payload))


def parse_record(head):
    """Inverse of head_record: dict of the 32-byte head."""
    (magic, ver, model, dtype, flags, frame, node, group, C, H, W, blen, ty, tx, crc) = _REC.unpack(bytes(head))
    return dict(magic=magic, version=ver, model=model, dtype=dtype, flags=flags, frame_id=frame, node=node,
                group=group, C=C, H=H, W=W, byte_len=blen, tile_y=ty, tile_x=tx, crc32=crc)


def hex_lines(values, bits):
    n = (bits + 3) // 4
    return "".join("%0*x\n" % (n, v & ((1 << bits) - 1)) for v in values)


def bytes_to_hex256(data):
    """Little-endian 256-bit hex lines (byte 0 = bits 7:0 = last two hex digits of the line)."""
    data = bytes(data)
    if len(data) % 32:
        data += bytes(32 - len(data) % 32)
    out = []
    for i in range(0, len(data), 32):
        out.append(data[i:i + 32][::-1].hex())
    return "\n".join(out) + ("\n" if out else "")


def hex256_to_bytes(text):
    out = bytearray()
    for ln in text.split():
        out += bytes.fromhex(ln)[::-1]
    return bytes(out)
