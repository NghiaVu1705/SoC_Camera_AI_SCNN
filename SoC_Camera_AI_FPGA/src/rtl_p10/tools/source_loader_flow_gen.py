#!/usr/bin/env python3
"""source_loader_flow_gen.py - stimulus of tb_eits_p10_source_loader_flow (VM-15 T2, canonical-flow integration).

usage: python3 -B source_loader_flow_gen.py <case> <outdir> [--repo-root DIR]
       python3 -B source_loader_flow_gen.py --list

Builds one audit case of the canonical conv-flow harness (Verification/canonical_flow:
gen_case.py synthetic layers and gen_real.py layers with the shipped weights/shapes) and
writes into <outdir> exactly the hex files of the harness (manifest.hex cmd.hex proof.hex
wt.hex exp.hex; src.hex is the behavioural loader's stimulus and is NOT used by the flow TB)
plus ddr.hex: the source tensor as the DDR image the source loader reads (CHW int8, base
0x1000_0000, one 256-bit beat per line, byte 0 at bit 0; layout DENSE_S1: the bit-packed spike
image, byte c*(in_h*in_w/8) + y*(in_w/8) + x/8, bit x%8).

Two audit cases (dense_s1, r_coarse_spike_proj) use in_w = 27 and a tile width of 11, which the
packed spike image of the loader (in_W/8 pitch) cannot express; they are run in the geometry of
the real node 10 (in_w multiple of 8, tile widths 16/8) as dense_s1_w24 / r_coarse_spike_proj_w24.
"""
import os
import random
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))

HEAP = 0x10000000


def setup(root):
    os.environ["EITS_FPGA_ROOT"] = root
    sys.path.insert(0, os.path.join(root, "Verification", "canonical_flow"))
    import gen_case as GC
    import gen_real as GR
    return GC, GR


S1_REPLACED = ("dense_s1", "r_coarse_spike_proj")      # in_w = 27 / tile width 11: not expressible, see below


def all_cases(GC, GR):
    names = [n for n in sorted(GC.CASES) + sorted(GR.REAL) if n not in S1_REPLACED]
    return names + ["dense_s1_w24", "r_coarse_spike_proj_w24"]


def build(GC, GR, name, outdir):
    G = GC.G
    if name == "dense_s1_w24":
        rng = random.Random(20261111 + sum(map(ord, name)))
        L = GC.Layer(rng, GC.DENSE, 64, 24, 8, 24, 1, 1, 1, 1, 0, 0, 0, 0, relu=False, packed=True)
        L.bias = [rng.randint(-300, 300) for _ in range(L.cout)]
        L.SH = [rng.randint(22, 24) for _ in range(L.cout)]
        cmds = [dict(g=1, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
                dict(g=0, ty=0, tx=16, th=8, tw=8, pool=1, reload=True)]
        ident = G.identity(G.sha256(("audit-" + name).encode()), 1)
        GC.emit_case(outdir, L, cmds, ident)
    elif name == "r_coarse_spike_proj_w24":
        model, idx, node = GR.select_node("coarse:p4_spike_proj")
        L = GR.layer_from_node(model, idx, node, 8, 24)
        wt, group_lanes = GR.shipped_assets(node, L)
        cmds = [dict(g=3, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
                dict(g=0, ty=0, tx=16, th=8, tw=8, pool=1, reload=True)]
        ident = G.identity(G.sha256(("real-" + name).encode()), 1)
        GC.emit_case(outdir, L, cmds, ident, wt=wt, group_lanes=group_lanes)
    elif name in GC.CASES:
        rng = random.Random(20261111 + sum(map(ord, name)))
        L, cmds = GC.CASES[name](rng)
        ident = G.identity(G.sha256(("audit-" + name).encode()), 1)
        GC.emit_case(outdir, L, cmds, ident)
    elif name in GR.REAL:
        ref, in_h, in_w, cmds = GR.REAL[name]
        model, idx, node = GR.select_node(ref)
        L = GR.layer_from_node(model, idx, node, in_h, in_w)
        wt, group_lanes = GR.shipped_assets(node, L)
        ident = G.identity(G.sha256(("real-" + name).encode()), 1)
        GC.emit_case(outdir, L, cmds, ident, wt=wt, group_lanes=group_lanes)
    else:
        raise SystemExit("unknown case %r" % name)
    # DDR image of the source tensor
    data = bytearray()
    if L.packed:
        assert L.in_w % 8 == 0, "packed S1 image needs in_w % 8 == 0"
        pitch = L.in_w // 8
        data = bytearray(L.cin * L.in_h * pitch)
        for c in range(L.cin):
            for y in range(L.in_h):
                for x in range(L.in_w):
                    if L.X[c][y][x] & 1:
                        data[c * L.in_h * pitch + y * pitch + (x >> 3)] |= 1 << (x & 7)
    else:
        for c in range(L.cin):
            for y in range(L.in_h):
                for x in range(L.in_w):
                    data.append(L.X[c][y][x] & 0xFF)
    while len(data) % 32:
        data.append(0)
    lines = []
    for i in range(0, len(data), 32):
        lines.append("".join("%02x" % b for b in reversed(data[i:i + 32])))
    if len(lines) > 4096:
        raise SystemExit("source tensor needs %d beats, the testbench DDR holds 4096" % len(lines))
    with open(os.path.join(outdir, "ddr.hex"), "w") as f:
        f.write("\n".join(lines) + "\n")
    # The flow TB loads fixed-capacity memories with $readmemh. Keep the
    # unused words unknown and eliminate short-file warnings on valid cases.
    limits = {"manifest.hex": 64, "cmd.hex": 16, "proof.hex": 16,
              "wt.hex": 24576, "exp.hex": 4096, "ddr.hex": 4096}
    for fname, limit in limits.items():
        fixture = os.path.join(outdir, fname)
        with open(fixture, encoding="ascii") as f:
            words = f.read().splitlines()
        if not words or len(words) > limit:
            raise SystemExit("%s: %d words outside fixture capacity 1..%d" % (fname, len(words), limit))
        unknown_word = "x" * len(words[0]) + "\n"
        with open(fixture, "a", encoding="ascii") as f:
            f.write(unknown_word * (limit - len(words)))
    print("flow case %s: kind=%d cin=%d in=%dx%d packed=%s ddr_beats=%d cmds=%d" %
          (name, L.kind, L.cin, L.in_h, L.in_w, L.packed, len(lines), len(cmds)))


def main():
    root = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
    args = sys.argv[1:]
    if "--repo-root" in args:
        i = args.index("--repo-root")
        root = os.path.abspath(args[i + 1])
        del args[i:i + 2]
    GC, GR = setup(root)
    if args == ["--list"]:
        print("\n".join(all_cases(GC, GR)))
        return
    if len(args) != 2:
        raise SystemExit(__doc__)
    name, outdir = args
    pkg = os.path.dirname(root)
    out = os.path.abspath(outdir)
    if out == pkg or out.startswith(pkg + os.sep):
        raise SystemExit("refusing to write inside the package: %s" % out)
    os.makedirs(out, exist_ok=True)
    build(GC, GR, name, out)


if __name__ == "__main__":
    main()
