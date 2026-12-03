#!/usr/bin/env python3
"""print the first N detailed timing paths (from/to/slack/node chain) of a GowinSynthesis report
usage: paths.py <rpt.html> [N]"""
import re, sys, html
t = open(sys.argv[1], errors='replace').read()
n = int(sys.argv[2]) if len(sys.argv) > 2 else 2
t = re.sub(r'<style.*?</style>', '', t, flags=re.S)
t = re.sub(r'<[^>]+>', '\t', t)
t = html.unescape(t)
toks = [x.strip() for x in re.split(r'[\t\n]+', t) if x.strip()]
starts = [i for i, x in enumerate(toks) if re.fullmatch(r'Path[\s\xa0]+\d+', x)]
for si in starts[:n]:
    d = {}
    k = si
    while k < len(toks) and toks[k] != 'Data Arrival Path:':
        if toks[k] in ('Slack', 'From', 'To', 'Launch Clk', 'Latch Clk', 'Data Arrival Time', 'Data Required Time'):
            d[toks[k]] = toks[k + 1]
        k += 1
    print(toks[si], d)
    # arrival path: groups of AT, DELAY, TYPE, RF, FANOUT, NODE
    k += 1
    while toks[k] != 'NODE':
        k += 1
    k += 1
    chain = []
    while k < len(toks) and toks[k] != 'Data Required Path:':
        chain.append(toks[k]); k += 1
    # entries come as (AT, DELAY, TYPE, RF, FANOUT, NODE) -- first rows have fewer fields; print raw trimmed
    out = []
    i = 0
    while i < len(chain):
        row = chain[i:i + 6]
        out.append(' '.join(row))
        i += 6
    for r in out:
        print('   ', r)
