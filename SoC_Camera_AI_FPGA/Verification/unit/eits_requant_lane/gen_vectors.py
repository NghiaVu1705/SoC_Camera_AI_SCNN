#!/usr/bin/env python3
"""Generate requant_lane vectors from scripts/requant_scalar_reference.py.

Output line: acc(8 hex) multiplier(6 hex) shift(2 hex) relu(1 hex) tag(8 hex)
             value(2 hex) error(1) scaled32(8 hex) scaled32_error(1)
Deterministic seed; directed corners + random.
"""
import random
import sys

sys.path.insert(0, ".")
from scripts.requant_scalar_reference import requant_s8  # noqa: E402

rng = random.Random(20261109)
rows = []


def add(acc, mult, shift, relu, tag):
    m = acc * mult
    error = 1 if shift > 55 else 0
    if shift > 55:
        value = 0
    else:
        value = requant_s8(acc, mult, shift, relu=bool(relu))
    rounded = None
    if shift <= 55:
        if shift == 0:
            rounded = m
        else:
            mag = -m if m < 0 else m
            q, r = divmod(mag, 1 << shift)
            h = 1 << (shift - 1)
            if r > h or (r == h and q & 1):
                q += 1
            rounded = -q if m < 0 else q
    scaled32_err = 1 if (error or rounded is None or not (-(2**31) <= rounded <= 2**31 - 1)) else 0
    scaled32 = 0 if scaled32_err else rounded & 0xFFFFFFFF
    rows.append((acc & 0xFFFFFFFF, mult & 0xFFFFFF, shift & 0x3F, relu & 1, tag & 0xFFFFFFFF,
                 value & 0xFF, error, scaled32 & 0xFFFFFFFF, scaled32_err))


# directed corners
corners = [
    (5, 1, 1), (3, 1, 1), (-5, 1, 1), (2, 1, 2), (6, 1, 2),
    (1000, 1, 0), (-1000, 1, 0), (2**31 - 1, 2**24 - 1, 0),
    (5, 3, 56), (-2**31, 2**24 - 1, 55), (2**31 - 1, 2**24 - 1, 55),
    (0, 0, 0), (0, 2**24 - 1, 55), (1 << 30, 1, 31), (-(1 << 30), 1, 31),
]
for i, (a, m, s) in enumerate(corners):
    for relu in (0, 1):
        add(a, m, s, relu, i)

for i in range(24000):
    acc = rng.choice([rng.randint(-2**31, 2**31 - 1),
                      rng.randint(-600, 600), rng.choice([-2**31, -1, 0, 1, 2**31 - 1])])
    mult = rng.choice([rng.randint(0, 2**24 - 1), rng.randint(0, 8),
                       rng.choice([0, 1, 2, 3, 2**24 - 1])])
    shift = rng.choice([rng.randint(0, 63), rng.randint(0, 8),
                        rng.choice([0, 1, 2, 55, 56, 63])])
    add(acc, mult, shift, rng.randint(0, 1), i & 0xFFFFFFFF)

with open(sys.argv[1], "w") as f:
    for r in rows:
        f.write("%08x %06x %02x %x %08x %02x %x %08x %x\n" % r)
print(f"requant vectors={len(rows)} seed=20261109")
