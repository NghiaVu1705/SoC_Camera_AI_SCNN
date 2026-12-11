#!/usr/bin/env python3
"""tensor_writer_crc_gen.py - mask table of the 256-bit-per-cycle CRC-32 of eits_p10_head_writer (CR-P0-09).

    tensor_writer_crc_gen.py                  print the localparam literal (CRC_M) of eits_p10_head_writer.v
    tensor_writer_crc_gen.py --check FILE     verify that FILE contains exactly this literal (exit 1 otherwise)
    tensor_writer_crc_gen.py --selftest       prove the table against zlib.crc32 on random buffers (exit 1 on a miss)

The reflected CRC-32 (polynomial 0xEDB88320, init 0xFFFFFFFF, final XOR) of a byte stream is processed 32 bytes per
cycle: next = F(crc, d) with d[8*i+b] = bit b of byte i of the beat (LSB first, byte 0 first).  F is linear over
GF(2) in {crc[31:0], d[255:0]}; output bit j is the XOR of the input bits selected by mask M_j of 288 bits
(bits 255..0 = d, bits 287..256 = crc).  The RTL evaluates  next[j] = ^({crc, d} & CRC_M[288*j +: 288])  so the
synthesis tool sees a flat XOR of at most ~150 inputs per bit (4 LUT4 levels) instead of a 256-step serial chain.
"""
import os
import random
import sys
import zlib

sys.dont_write_bytecode = True
POLY = 0xEDB88320


def step(crc, d):
    """Serial reference: 256 bit steps, LSB first (the function the table replaces)."""
    for i in range(256):
        fb = (crc ^ (d >> i)) & 1
        crc = (crc >> 1) ^ (POLY if fb else 0)
    return crc


def masks():
    m = [0] * 32
    for i in range(288):
        out = step(1 << (i - 256), 0) if i >= 256 else step(0, 1 << i)
        for j in range(32):
            if (out >> j) & 1:
                m[j] |= 1 << i
    return m


def literal():
    m = masks()
    v = 0
    for j in range(32):
        v |= m[j] << (288 * j)
    return "9216'h%0576x" % v


def apply(table_masks, crc, d):
    v = (crc << 256) | d
    out = 0
    for j in range(32):
        out |= (bin(v & table_masks[j]).count("1") & 1) << j
    return out


def selftest():
    m = masks()
    rng = random.Random(20261111)
    for _ in range(200):
        crc, d = rng.getrandbits(32), rng.getrandbits(256)
        assert apply(m, crc, d) == step(crc, d)
    for n in (1, 2, 3, 7, 24, 192):
        data = bytes(rng.getrandbits(8) for _ in range(32 * n))
        crc = 0xFFFFFFFF
        for k in range(n):
            crc = apply(m, crc, int.from_bytes(data[32 * k:32 * k + 32], "little"))
        assert (crc ^ 0xFFFFFFFF) == (zlib.crc32(data) & 0xFFFFFFFF), "zlib mismatch for %d beats" % n
    print("TW-CRC: table matches the serial reference and zlib.crc32 (200 random steps, 6 buffers up to 6144 B)")
    return 0


def main():
    if "--selftest" in sys.argv:
        return selftest()
    lit = literal()
    if "--check" in sys.argv:
        path = sys.argv[sys.argv.index("--check") + 1]
        if lit in open(path).read():
            print("TW-CRC: %s contains the generated CRC_M literal" % path)
            return 0
        print("TW-CRC: FAIL: %s does not contain the generated CRC_M literal" % path)
        return 1
    print(lit)
    return 0


if __name__ == "__main__":
    sys.exit(main())
