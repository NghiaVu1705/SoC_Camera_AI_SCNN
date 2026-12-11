#!/usr/bin/env python3
"""Structural clock/reset-domain check for eits_lif_serial_join (Q5 review, 10/11/2026).

Usage: python3 -B cdc_rdc_check.py RTL.v OUTDIR [--top eits_lif_serial_join]

Runs Yosys (read_verilog -sv; hierarchy -check; proc; opt_clean; write_json) and reports, from the netlist:
  * every sequential cell by type ($dff/$dffe/$adff/$sdff/latch/...), so async-reset flops are counted;
  * the set of nets driving the CLK pin of every flop (must be exactly {clk});
  * which async-control pins (ARST/ALOAD/SET/CLR) are connected, and to what;
  * everything rst_n reaches: through combinational cells only (outputs, flop D/enable/sync-reset pins);
  * whether rst_n reaches a clock pin or an async pin through logic (it must not).
Static structure only: it is not a timing/STA result and does not replace recovery/removal analysis at top level.
"""
import json, subprocess, sys, os, collections

def main():
    rtl, out = sys.argv[1], sys.argv[2]
    top = sys.argv[sys.argv.index('--top') + 1] if '--top' in sys.argv else 'eits_lif_serial_join'
    os.makedirs(out, exist_ok=True)
    js = os.path.join(out, 'netlist.json')
    cmd = ['yosys', '-q', '-p', f'read_verilog -sv {rtl}; hierarchy -check -top {top}; proc; opt_clean; write_json {js}']
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=280)
    open(os.path.join(out, 'yosys.log'), 'w').write(r.stdout + r.stderr)
    print('yosys rc', r.returncode)
    if r.returncode != 0:
        print('YOSYS_FAILED'); sys.exit(2)
    d = json.load(open(js))
    mod = d['modules'][top]
    nets = collections.defaultdict(set)          # bit -> names
    for name, n in mod['netnames'].items():
        for b in n['bits']:
            if isinstance(b, int): nets[b].add(name)
    def names(bits):
        s = set()
        for b in bits:
            if isinstance(b, int): s |= nets.get(b, set())
            else: s.add('const' + str(b))
        return s
    ports = {p: v for p, v in mod['ports'].items()}
    in_bits = {b for p, v in ports.items() if v['direction'] == 'input' for b in v['bits'] if isinstance(b, int)}
    out_bit_name = {}
    for p, v in ports.items():
        if v['direction'] == 'output':
            for i, b in enumerate(v['bits']):
                if isinstance(b, int): out_bit_name.setdefault(b, []).append(f'{p}[{i}]')
    seq_types = collections.Counter(); clk_nets = collections.Counter(); async_pins = collections.Counter()
    flops = []
    for cname, c in mod['cells'].items():
        t = c['type']
        low = t.lower()
        if 'dff' in low or 'dlatch' in low or t in ('$sr', '$mem', '$mem_v2') or 'adlatch' in low:
            seq_types[t] += 1
            flops.append((cname, c))
    for cname, c in flops:
        con = c['connections']
        if 'CLK' in con:
            clk_nets[tuple(sorted(names(con['CLK'])))] += 1
        for pin in ('ARST', 'ALOAD', 'SET', 'CLR', 'EN'):
            if pin in con and c['type'].startswith('$a'):
                async_pins[(c['type'], pin, tuple(sorted(names(con[pin]))))] += 1
    # combinational reach from rst_n
    rst_bits = set(ports['rst_n']['bits'])
    edges = collections.defaultdict(set)
    flop_names = {n for n, _ in flops}
    for cname, c in mod['cells'].items():
        if cname in flop_names: continue
        ins = [b for p, bs in c['connections'].items() if c['port_directions'].get(p) == 'input' for b in bs if isinstance(b, int)]
        outs = [b for p, bs in c['connections'].items() if c['port_directions'].get(p) == 'output' for b in bs if isinstance(b, int)]
        for i in ins:
            edges[i].update(outs)
    seen = set(b for b in rst_bits if isinstance(b, int)); stack = list(seen)
    while stack:
        b = stack.pop()
        for o in edges.get(b, ()):
            if o not in seen: seen.add(o); stack.append(o)
    reached_out = sorted({n for b in seen for n in out_bit_name.get(b, [])})
    reached_out_ports = sorted({n.split('[')[0] for n in reached_out})
    pin_hits = collections.Counter()
    for cname, c in flops:
        for pin, bs in c['connections'].items():
            if c['port_directions'].get(pin) != 'input': continue
            if any(isinstance(b, int) and b in seen for b in bs):
                pin_hits[(c['type'], pin)] += 1
    print('sequential cells by type:', dict(seq_types))
    print('flop CLK nets:', {','.join(k): v for k, v in clk_nets.items()})
    print('async-capable flops ($adff*):', sum(v for k, v in seq_types.items() if k.startswith('$a')))
    print('async pin connections:', {f'{k[0]}.{k[1]}<-{",".join(k[2])}': v for k, v in async_pins.items()})
    print('latches:', sum(v for k, v in seq_types.items() if 'latch' in k.lower()))
    print('rst_n reaches output ports combinationally (%d ports):' % len(reached_out_ports), ' '.join(reached_out_ports))
    print('rst_n reaches flop pins (cell type.pin: count):', {f'{k[0]}.{k[1]}': v for k, v in sorted(pin_hits.items())})
    bad = [k for k in pin_hits if k[1] in ('CLK', 'ARST', 'ALOAD', 'SET', 'CLR')]
    print('rst_n reaches a CLK or async pin through logic:', 'YES ' + str(bad) if bad else 'NO')
    direct_async = [k for k in async_pins if 'rst_n' in k[2]]
    print('flops whose async pin is rst_n directly:', sum(async_pins[k] for k in direct_async))
    if '--tb' in sys.argv:
        import re
        tbtxt = open(sys.argv[sys.argv.index('--tb') + 1]).read()
        m = re.search(r'wire \[\d+:0\] gated_all = \{(.*?)\};', tbtxt, re.S)
        tb_ports = set(re.findall(r'[A-Za-z_][A-Za-z0-9_]*', m.group(1))) if m else set()
        missing = sorted(set(reached_out_ports) - tb_ports); extra = sorted(tb_ports - set(reached_out_ports))
        print('TB gated_all vs netlist: tb=%d netlist=%d missing_in_tb=%s extra_in_tb=%s' % (len(tb_ports), len(reached_out_ports), missing, extra))
    json.dump({'seq_types': seq_types, 'clk_nets': {','.join(k): v for k, v in clk_nets.items()},
               'reached_output_ports': reached_out_ports, 'pin_hits': {f'{k[0]}.{k[1]}': v for k, v in pin_hits.items()}},
              open(os.path.join(out, 'summary.json'), 'w'), indent=1)

if __name__ == '__main__':
    main()
