#!/usr/bin/env python3
"""Compare the RTL snapshot with the recorded SHA-256 lists in pins/. Usage: check_pins.py RTL_DIR PINS_DIR"""
import sys, hashlib, os
rtl, pins = sys.argv[1], sys.argv[2]
def load(p):
    d = {}
    for l in open(p):
        if l.startswith('#') or not l.strip(): continue
        h, n = l.split(); d[n] = h
    return d
ok = True
for name in ('rtl_pins_8.sha256', 'rtl_canonical_40.sha256'):
    exp = load(os.path.join(pins, name)); bad = []
    for n, h in exp.items():
        p = os.path.join(rtl, n)
        got = hashlib.sha256(open(p, 'rb').read()).hexdigest() if os.path.exists(p) else None
        if got != h: bad.append(n)
    extra = sorted(set(f for f in os.listdir(rtl) if f.endswith('.v')) - set(exp)) if name.endswith('40.sha256') else []
    print(f'{name}: {len(exp) - len(bad)}/{len(exp)} MATCH' + (f' MISMATCH={bad}' if bad else '') + (f' EXTRA_FILES={extra}' if extra else ''))
    ok = ok and not bad and not extra
# P10 variants of canonical modules (RTL Plan P12-10 / prompt section on variants): new files src/rtl_p10/eits_p10_*.v whose SHA-256
# is pinned in a NEW list (the canonical lists above stay untouched). Optional: skipped when the list does not exist.
vl = os.path.join(pins, 'p10_variants.sha256')
if os.path.exists(vl):
    p10 = os.path.join(os.path.dirname(os.path.abspath(rtl)), 'rtl_p10')
    exp = load(vl); bad = []
    for n, h in exp.items():
        p = os.path.join(p10, n)
        got = hashlib.sha256(open(p, 'rb').read()).hexdigest() if os.path.exists(p) else None
        if got != h: bad.append(n)
    print(f'p10_variants.sha256: {len(exp) - len(bad)}/{len(exp)} MATCH' + (f' MISMATCH={bad}' if bad else ''))
    ok = ok and not bad
print('PINS', 'PASS' if ok else 'FAIL'); sys.exit(0 if ok else 1)
