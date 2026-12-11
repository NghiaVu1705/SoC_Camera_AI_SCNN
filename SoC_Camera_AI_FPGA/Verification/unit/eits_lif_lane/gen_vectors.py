#!/usr/bin/env python3
"""Generate lif_lane vectors from scripts/lif_scalar_reference.py.

Line: state_valid old(4) current(8) threshold(4) tag(8) state(4) spike sat error
For an invalid threshold (0 or bit15 set) the oracle rejects the call; the RTL
contract is: error=1, no spike, state=clipped (spec A6.4).
"""
import random
import sys

sys.path.insert(0, ".")
from scripts.lif_scalar_reference import lif_step_s16  # noqa: E402

rng = random.Random(20261109)
rows = []


def add(sv, old, cur, thr, tag):
    if 1 <= thr <= 32767:
        state, spike, sat = lif_step_s16(old, cur, thr, state_valid=bool(sv))
        err = 0
    else:
        eff = old if sv else 0
        integ = eff - (eff >> 3) + cur
        sat = integ < -32768 or integ > 32767
        state = max(-32768, min(32767, integ))
        spike = False
        err = 1
    rows.append((sv, old & 0xFFFF, cur & 0xFFFFFFFF, thr & 0xFFFF, tag & 0xFFFFFFFF,
                 state & 0xFFFF, int(spike), int(sat), err))


for old in (-32768, -32769 + 1, -2, -1, 0, 1, 7, 8, 1000, 32767):
    for sv in (0, 1):
        add(sv, old, 0, 1000, len(rows))
        add(sv, old, -2**31, 1, len(rows))
        add(sv, old, 2**31 - 1, 32767, len(rows))
        add(sv, old, 9000, 1000, len(rows))
        add(sv, old, 0, 0, len(rows))
        add(sv, old, 0, 0x8000, len(rows))

for i in range(24000):
    old = rng.choice([rng.randint(-32768, 32767), rng.choice([-32768, -1, 0, 7, 8, 32767])])
    cur = rng.choice([rng.randint(-2**31, 2**31 - 1), rng.randint(-100000, 100000),
                      rng.choice([-2**31, 2**31 - 1, 0, 1])])
    thr = rng.choice([rng.randint(1, 32767), rng.choice([1, 2, 32767, 0, 0x8000, 0xFFFF])])
    add(rng.randint(0, 1), old, cur, thr, i & 0xFFFFFFFF)

with open(sys.argv[1], "w") as f:
    for r in rows:
        f.write("%x %04x %08x %04x %08x %04x %x %x %x\n" % r)
print(f"lif vectors={len(rows)} seed=20261109")
