#!/usr/bin/env python3
"""Module coverage of the unit TBs: C = the TB's own DUT, G = compiled in the closure of a parent TB (indirect), - = none.

Usage: module_coverage.py RTL_DIR run_unit_tb.sh. 'Covered' means the module is compiled in a TB closure; it is not a
code/functional coverage measurement. The 11 expected-uncovered modules are the open items of the Verification Plan.
"""
import re, sys, glob, os
rtl, runner = sys.argv[1], sys.argv[2]
def strip(s):
    s = re.sub(r'/\*.*?\*/', '', s, flags=re.S); return re.sub(r'//[^\n]*', '', s)
defn = {}
for f in sorted(glob.glob(rtl + '/*.v')):
    for m in re.finditer(r'(?m)^\s*module\s+(\w+)', strip(open(f, errors='ignore').read())): defn[m.group(1)] = os.path.basename(f)
sh = open(runner).read(); cov = {}
for m in re.finditer(r'\n\s*(eits_\w+)\)\s+SRC=\((.*?)\)\s*;;', sh):
    tb = m.group(1); fs = set(re.findall(r'\$RTL/(\w+\.v)', m.group(2)))
    for mod, fn in defn.items():
        if fn in fs: cov[mod] = 'C' if mod == tb else cov.get(mod, 'G') if cov.get(mod) != 'C' else 'C'
expected_open = {'eits_add_pair_controller', 'eits_conv_parent_adapter', 'eits_conv_tile_controller', 'eits_lif_serial_join_guarded_screen',
                 'eits_lif_state_store_guarded_screen', 'eits_mean96_adapter', 'eits_mean96_service_frontend', 'eits_output_store_guarded_screen',
                 'eits_source_hub_guarded_screen', 'eits_spike_store_guarded_screen', 'eits_weight_bank_guarded_screen'}
open_now = sorted(set(defn) - set(cov))
print('modules: %d  covered: %d (C=%d G=%d)  uncovered: %d' % (len(defn), len(cov), sum(v == 'C' for v in cov.values()), sum(v == 'G' for v in cov.values()), len(open_now)))
for m in sorted(defn): print('  %-46s %s' % (m, cov.get(m, '-')))
print('uncovered == plan open list:', set(open_now) == expected_open, '| extra:', sorted(set(open_now) - expected_open), '| now covered vs plan:', sorted(expected_open - set(open_now)))
