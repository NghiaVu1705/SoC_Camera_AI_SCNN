#!/usr/bin/env python3
"""Generate a DUT-vs-DUT equivalence TB from an existing single-DUT testbench.

Usage: gen_equiv.py <src_tb.v> <out_tb.v> <ref_module> <var_module> <new_tb_name> <verdict_prefix> <needle>

It finds the reference instance line (given verbatim as <needle>), copies the TB, declares a `_v` copy of
every output (wire-declared) port, instantiates the variant with the same connections, and adds a per-cycle
comparator.  The reference DUT keeps all of its original oracle checks; the variant only has to match it.
"""
import re, sys

src_path, out_path, ref_mod, var_mod, new_name, verdict, needle = sys.argv[1:8]
owner_override = sys.argv[8] if len(sys.argv) > 8 else None
src = open(src_path).read()
i = src.find(needle)
assert i > 0, 'needle not found'
# find the end of THIS instance by balancing parentheses from the port list opener
start = i + len(needle) - 1          # index of the '(' that opens the port list
assert src[start] == '('
depth = 0
j = start
while j < len(src):
    if src[j] == '(':
        depth += 1
    elif src[j] == ')':
        depth -= 1
        if depth == 0:
            break
    j += 1
assert depth == 0, 'unbalanced port list'
assert src[j+1] == ';', 'instance does not end with );'
body = src[start+1:j]
ports = re.findall(r'\.(\w+)\(([^)]+)\)', body)
wmap = {}
for w, names in re.findall(r'^    wire\s*(\[[^\]]*\])?\s*([^;]+);', src, re.M):
    for n in names.split(','):
        wmap[n.strip()] = (w or '').strip()
seen = []
for p, s in ports:
    s = s.strip()
    if s in wmap and s not in seen:
        seen.append(s)
decls = ['    wire %s%s_v;' % ((wmap[s] + ' ') if wmap[s] else '', s) for s in seen]

def rep(mm):
    sig = mm.group(2).strip()
    return '.%s(%s_v)' % (mm.group(1), sig) if sig in wmap else mm.group(0)

vbody = [re.sub(r'\.(\w+)\(([^)]+)\)', rep, line) for line in body.split('\n')]
var_inst = '\n    %s u_var (' % var_mod + '\n'.join(vbody) + ');\n'
cmp = ['', '    // DUT-vs-DUT comparison every cycle (P10 variant equivalence, D1 / VM-03)',
       '    reg cmp_en = 1\'b1;', '    always @(posedge clk) begin', '        if (rst_n && cmp_en) begin']
for s in seen:
    cmp.append('            checks = checks + 1;')
    # NOTE: the reference may legitimately drive X before its first use; a defined value must match.
    cmp.append('            if (!$isunknown(%s) && (%s !== %s_v)) begin errors = errors + 1; $display("%s: MISMATCH %s ref=%%h var=%%h (t=%%0t)", %s, %s_v, $time); end'
               % (s, s, s, verdict, s, s, s))
cmp += ['        end', '    end', '']
# rename the module that CONTAINS the instance (a TB file may start with helper modules)
pre = src[:i]
mods = list(re.finditer(r'^module\s+(\w+)', pre, re.M))
assert mods, 'no module before the instance'
owner = owner_override if owner_override else mods[-1].group(1)
out = src.replace('module ' + owner, 'module ' + new_name, 1)
out = out.replace(':', ': ').replace(': ', ': ')
out = re.sub(r'\bTB_[A-Z0-9_]+:', verdict + ':', out)
line_start = out.rindex("\n", 0, out.find(needle)) + 1
out = out[:line_start] + '\n'.join(decls) + '\n' + out[line_start:]
out = out.replace(body + ');', body + ');' + var_inst + '\n'.join(cmp), 1)
open(out_path, 'w').write(out)
print('generated %s: %d ports, %d outputs compared, %d lines' % (out_path, len(ports), len(seen), len(out.splitlines())))
