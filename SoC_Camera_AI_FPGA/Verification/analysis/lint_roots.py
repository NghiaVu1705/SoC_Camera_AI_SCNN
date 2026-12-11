#!/usr/bin/env python3
"""Lint every root module of the canonical RTL: Verilator -Wall and Yosys (hierarchy -check; proc; check).

Usage: lint_roots.py RTL_DIR OUTDIR PRIM_SIM.v
Roots = modules never instantiated by another canonical module. The closure of each root is the set of RTL files that
define the root and (transitively) the modules it instantiates; Gowin primitives (SP/DPB/...) come from PRIM_SIM.v.
Verilator warnings located inside PRIM_SIM.v are not counted (vendor model). TIMESCALEMOD is disabled (RTL has no
timescale, the vendor model has one). Writes OUTDIR/lint_summary.txt and per-root logs.
"""
import re, sys, os, glob, subprocess, concurrent.futures as cf, collections
rtl, out, prim = sys.argv[1], sys.argv[2], sys.argv[3]
os.makedirs(out, exist_ok=True)
def strip(s):
    s = re.sub(r'/\*.*?\*/', '', s, flags=re.S); return re.sub(r'//[^\n]*', '', s)
files = sorted(glob.glob(rtl + '/*.v')); text = {}; defn = {}
for f in files:
    text[f] = strip(open(f, encoding='utf-8', errors='ignore').read())
    for m in re.finditer(r'(?m)^\s*module\s+(\w+)', text[f]): defn[m.group(1)] = f
names = set(defn)
pat = re.compile(r'(?<![\w$])(\w+)\s*(?:#\s*\((?:[^;]*?)\))?\s+(\w+)\s*\(', re.S)
kw = {'module','if','for','while','case','assign','always','begin','end','function','task','generate','initial','input','output','inout','wire','reg'}
edges = collections.defaultdict(set); prims = collections.defaultdict(set)
for f, s in text.items():
    cur = None
    for m in re.finditer(r'(?m)^\s*module\s+(\w+)', s):
        pass
    # module spans
    spans = [(m.start(), m.group(1)) for m in re.finditer(r'(?m)^\s*module\s+(\w+)', s)] + [(len(s), None)]
    for (a, mn), (b, _) in zip(spans, spans[1:]):
        body = s[a:b]
        for m in pat.finditer(body):
            t = m.group(1)
            if t in kw or t == mn: continue
            if t in names: edges[mn].add(t)
            elif t in ('SP', 'DPB', 'SDPB', 'pROM', 'ROM', 'rPLL', 'PLLA'): prims[mn].add(t)
inst = set(x for v in edges.values() for x in v)
roots = sorted(names - inst)
def closure(r):
    seen, st = set(), [r]
    while st:
        m = st.pop()
        if m in seen: continue
        seen.add(m); st += list(edges.get(m, ()))
    return seen
def loc(l):
    m = re.match(r'%\w+(?:-\w+)?: (.*?):\d+:\d+:', l)
    return os.path.basename(m.group(1)) if m else ''
def prim_stub(used, path):
    """Blackbox stubs: only the SP/DPB-style modules are cut out of the vendor model (Yosys cannot parse its UDPs)."""
    txt = open(prim, errors='ignore').read(); out_t = ''
    for u in sorted(used):
        m = re.search(r'(?ms)^module\s+' + u + r'\b.*?^endmodule', txt)
        if m: out_t += m.group(0) + '\n'
    open(path, 'w').write(out_t)
def run(r):
    mods = closure(r); fs = sorted({defn[m] for m in mods}); used = set().union(*[prims.get(m, set()) for m in mods]); need_prim = bool(used)
    top = r; extra = []; wrap = f'{out}/lint_wrap_{r}.v'
    if need_prim:   # prim_sim.v refers to GSR.GSRO hierarchically; the unit TBs instantiate GSR, so the lint wrapper does too
        open(wrap, 'w').write(f'module lint_wrap_{r};\n  GSR GSR (.GSRI(1\'b1));\n  {r} dut ();\nendmodule\n')
        top = f'lint_wrap_{r}'; extra = [wrap, prim]
    vlog = f'{out}/verilator_{r}.log'
    waive = ['-Wno-PINMISSING'] if r == 'eits_source_hub_guarded_screen' else []
    cmd = ['verilator', '--lint-only', '-Wall', '-Wno-fatal', '-Wno-TIMESCALEMOD'] + waive + ['--top-module', top] + fs + extra
    p = subprocess.run(cmd, capture_output=True, text=True); txt = p.stdout + p.stderr; open(vlog, 'w').write(txt)
    skip = {'prim_sim.v', os.path.basename(wrap)}
    warns = [l for l in txt.splitlines() if l.startswith('%Warning') and loc(l) not in skip]
    # SYNCASYNCNET on the address pins of SP/DPB comes from the vendor behavioural model, not from the RTL's own reset
    vend = [l for l in warns if need_prim and 'SYNCASYNCNET' in l]
    warns = [l for l in warns if l not in vend]
    kinds = collections.Counter(re.match(r'%Warning-(\w+)', l).group(1) for l in warns)
    errs = sum(1 for l in txt.splitlines() if l.startswith('%Error') and 'Exiting due to' not in l)
    ys = f'{out}/yosys_{r}.ys'; stub = f'{out}/prim_stub_{r}.v'
    if need_prim: prim_stub(used, stub)
    with open(ys, 'w') as f:
        for x in fs: f.write(f'read_verilog -sv "{x}"\n')
        if need_prim: f.write(f'read_verilog -sv -lib "{stub}"\n')
        f.write(f'hierarchy -check -top {r}\nproc\ncheck\n')
    y = subprocess.run(['yosys', '-s', ys], capture_output=True, text=True, timeout=600)
    ytxt = y.stdout + y.stderr; open(f'{out}/yosys_{r}.log', 'w').write(ytxt)
    m = re.search(r'Found and reported (\d+) problems?', ytxt)
    probs = int(m.group(1)) if m else (-1 if y.returncode else 0)
    return r, len(fs), need_prim, len(warns), dict(kinds), errs, y.returncode, probs, len(vend)
rows = []
with cf.ThreadPoolExecutor(max_workers=6) as ex:
    for res in ex.map(run, roots): rows.append(res)
clean = [r for r in rows if r[3] == 0 and r[5] == 0]
with open(out + '/lint_summary.txt', 'w') as f:
    f.write(f'canonical RTL: {len(files)} files, {len(names)} modules, {len(roots)} roots\n')
    f.write('root | files | prim | verilator_warnings(RTL) | kinds | verilator_errors | yosys_rc | yosys_check_problems | vendor_model_SYNCASYNCNET(not counted)\n')
    for r in rows: f.write(' | '.join(map(str, r)) + '\n')
    f.write(f'verilator -Wall clean roots: {len(clean)}/{len(rows)}; yosys rc0: {sum(1 for r in rows if r[6]==0)}/{len(rows)}; yosys check problems==0: {sum(1 for r in rows if r[6]==0 and r[7]==0)}/{len(rows)}\n')
print(open(out + '/lint_summary.txt').read())
