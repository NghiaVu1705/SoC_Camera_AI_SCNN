#!/usr/bin/env python3
"""Summarise a GowinSynthesis report directory: totals, Fmax per clock, IF0005 count, per-instance table.
usage: parse_syn.py <gwsynthesis dir containing <top>_syn.rpt.html and <top>.log> [instance-name-regex ...]
stdlib only; prints to stdout."""
import re, sys, html, os, glob

def text_of(path):
    t = open(path, errors='replace').read()
    t = re.sub(r'<style.*?</style>', '', t, flags=re.S)
    t = re.sub(r'<[^>]+>', '\t', t)
    t = html.unescape(t)
    t = re.sub(r'[ \t]*\t[ \t\t]*', '\t', t)
    t = re.sub(r'\n\s*\n+', '\n', t)
    return t

d = sys.argv[1]
rpts = glob.glob(os.path.join(d, '*_syn.rpt.html'))
if not rpts:
    print('no *_syn.rpt.html in', d); sys.exit(2)
rpt = rpts[0]
t = text_of(rpt)
toks = [x.strip() for x in t.replace('\n', '\t').split('\t') if x.strip()]
def after(label, n=1, start=0):
    for i in range(start, len(toks)):
        if toks[i] == label:
            return toks[i + 1:i + 1 + n], i
    return None, -1
res = {}
i0 = toks.index('Resource Usage Summary') if 'Resource Usage Summary' in toks else 0
for lab in ['Register', 'LUT', 'ALU', 'BSRAM', 'SSRAM', 'DSP', 'INV']:
    v, i = after(lab, 1, i0)
    res[lab] = v[0] if v else '?'
sub = {}
for lab in ['SDPB', 'SDPX9B', 'DPB', 'DPX9B', 'SP', 'SPX9', 'pROM', 'pROMX9', 'RAM16SDP4', 'DFFRE', 'DFFSE', 'DFFE', 'DFF', 'LUT2', 'LUT3', 'LUT4', 'MUX2_LUT5', 'MUX2_LUT6']:
    v, i = after(lab, 1, i0)
    if v and i < i0 + 120:
        sub[lab] = v[0]
print('TOTALS  LUT=%s ALU=%s FF(Register)=%s BSRAM=%s SSRAM=%s DSP=%s' % (res['LUT'], res['ALU'], res['Register'], res['BSRAM'], res.get('SSRAM', '?'), res.get('DSP', '?')))
print('CELLS  ', ' '.join('%s=%s' % kv for kv in sub.items()))
# Fmax
j = toks.index('Max Frequency Summary:') if 'Max Frequency Summary:' in toks else -1
if j >= 0:
    k = j + 1
    # header: NO. Clock Name Constraint Actual Fmax Logic Level Entity
    while k < len(toks) and toks[k] != 'Entity':
        k += 1
    k += 1
    while k + 5 < len(toks) and re.fullmatch(r'\d+', toks[k]):
        print('FMAX    clk=%s constraint=%s actual=%s logic_levels=%s entity=%s' % tuple(toks[k + 1:k + 6]))
        k += 6
# warnings / notes from the log
logs = glob.glob(os.path.join(d, '*.log'))
log = open(logs[0], errors='replace').read() if logs else ''
print('WARN IF0005 count =', len(re.findall(r'IF0005', log)))
for code in ['IF0005', 'IF0006', 'IF0007', 'IF0008', 'EX3', 'RE0', 'TA1132', 'CV0', 'EX0']:
    pass
codes = {}
for m in re.finditer(r'(WARN|ERROR|NOTE)\s+\((\w+)\)', log):
    codes[(m.group(1), m.group(2))] = codes.get((m.group(1), m.group(2)), 0) + 1
print('MESSAGES', ' '.join('%s(%s)x%d' % (a, b, c) for (a, b), c in sorted(codes.items())))
# per-instance resource table (own resources of each hierarchy instance, children excluded)
pats = [re.compile(p) for p in sys.argv[2:]]
resf = glob.glob(os.path.join(d, '*_syn_resource.html'))
if resf:
    tt = open(resf[0], errors='replace').read()
    tt = re.sub(r'<style.*?</style>', '', tt, flags=re.S)
    tt = re.sub(r'<[^>]+>', '\t', tt)
    tt = html.unescape(tt)
    tk = [x.strip() for x in re.split(r'[\t\n]+', tt) if x.strip()]
    if 'ROM16 NUMBER' in tk:
        k = tk.index('ROM16 NUMBER') + 1
        rows = []
        while k < len(tk):
            nm = tk[k]; k += 1
            if k < len(tk) and tk[k].startswith('('):
                k += 1
            vals = tk[k:k + 7]
            if len(vals) < 7:
                break
            rows.append((re.sub(r'\s*\(.*$', '', nm), vals))
            k += 7
        tot = [0, 0, 0, 0]
        for nm, v in rows:
            n = nm.strip('|- ')
            for ix, vi in enumerate([0, 1, 2, 4]):
                tot[ix] += int(v[vi]) if v[vi].isdigit() else 0
            if not pats or any(pp.search(n) for pp in pats):
                print('INST    %-24s REG=%-6s ALU=%-4s LUT=%-6s BSRAM=%-3s' % (n, v[0], v[1], v[2], v[4]))
        print('INSTSUM REG=%d ALU=%d LUT=%d BSRAM=%d (sum of the own-resource rows; LUT excludes the INV cells)' % tuple(tot))
# Utilization summary lines
for m in re.finditer(r'Logic\s*\t?\s*(\d+)\((\d+) LUT, (\d+) ALU\)', t):
    print('UTIL    Logic=%s (LUT incl. INV=%s, ALU=%s)' % (m.group(1), m.group(2), m.group(3)))
    break
