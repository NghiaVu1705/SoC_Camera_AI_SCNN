#!/usr/bin/env python3
"""p10_sl_flow_gen.py - stimulus generator of the canonical-flow integration test of the P10 source loader
(contract S3.2 test T2: "loader in place of the behavioural loader of tb_flow/tb_dbuf, conv outputs bit-exact for
the 10 synthetic + 11 real cases with the source taken from DDR").

For one case of Verification/canonical_flow/{gen_case.py,gen_real.py} it writes, into <outdir>:
  manifest.hex cmd.hex proof.hex wt.hex src.hex exp.hex   exactly the files tb_flow.v consumes (package generator
                                                          gen_case.emit_case: the plain-conv oracle, shipped weights)
  jobs.hex      128 bit per command, the loader job of every reload command (layout, pool, base, in_h, in_w, cbase,
                nchan, hp, wp, oy, ox of contract S5.2 computed by Verification/oracle/p10_sl_ref.py, same packing
                as the vectors of the module testbench); the generation and the pool of a job are taken by the
                testbench from cmd[1827:1764] / cmd[1763] of the command
  ddr.hex       the source tensor in DDR (CHW bytes, or the spike image of node 9 for PACKED_S1), one 256-bit beat per
                line (byte 0 = least significant), placed at flow_cfg.hex[0]; every other byte is poison 0xEE
  flow_cfg.hex  [0] tensor base address, [1] number of DDR beats, [2] number of commands
Cases: the 10 synthetic + 11 real audit cases and the node-10 geometry variants of the two PACKED_S1 audit cases
(in_w = 27 has no byte pitch; the loader supports the spike image pitch in_w/8 only):
  dense_s1_w40, r_coarse_spike_proj_w40.
usage: p10_sl_flow_gen.py <case> <outdir> [--repo-root R]      (python3 -B; <outdir> outside the package)
       p10_sl_flow_gen.py --list
Python 3.9 standard library only."""
import os
import random
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import p10_sl_ref as R                                   # noqa: E402

MEM_BASE = 0x10000000
MEM_BEATS = 2048                                           # 64 KiB image


def load_gens(root):
    os.environ["EITS_FPGA_ROOT"] = root
    sys.path.insert(0, os.path.join(root, "Verification", "canonical_flow"))
    import gen_case as GC                                   # noqa: E402
    import gen_real as GR                                   # noqa: E402
    return GC, GR


def case_list(root):
    GC, GR = load_gens(root)
    skip = ("dense_s1", "r_coarse_spike_proj")          # in_w = 27: no byte pitch (replaced by the _w40 variants)
    return [c for c in sorted(GC.CASES) + sorted(GR.REAL) if c not in skip] + ["dense_s1_w40", "r_coarse_spike_proj_w40"]


def build_case(root, name):
    """(Layer, commands, identity, shipped weights or None, group_lanes or None)"""
    GC, GR = load_gens(root)
    if name in GC.CASES:
        rng = random.Random(20261111 + sum(map(ord, name)))
        L, cmds = GC.CASES[name](rng)
        ident = GC.G.identity(GC.G.sha256(("audit-" + name).encode()), 1)
        return GC, L, cmds, ident, None, None
    if name in GR.REAL:
        ref, in_h, in_w, cmds = GR.REAL[name]
        model, idx, node = GR.select_node(ref)
        L = GR.layer_from_node(model, idx, node, in_h, in_w)
        wt, group_lanes = GR.shipped_assets(node, L)
        ident = GC.G.identity(GC.G.sha256(("real-" + name).encode()), 1)
        return GC, L, cmds, ident, wt, group_lanes
    if name == "dense_s1_w40":
        rng = random.Random(20261111 + sum(map(ord, "dense_s1")))
        L = GC.Layer(rng, GC.DENSE, 64, 24, 8, 40, 1, 1, 1, 1, 0, 0, 0, 0, relu=False, packed=True)
        L.bias = [rng.randint(-300, 300) for _ in range(L.cout)]
        L.SH = [rng.randint(22, 24) for _ in range(L.cout)]
        cmds = [dict(g=1, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
                dict(g=0, ty=0, tx=16, th=8, tw=16, pool=1, reload=True),
                dict(g=1, ty=0, tx=32, th=8, tw=8, pool=0, reload=True),
                dict(g=0, ty=0, tx=32, th=8, tw=8, pool=0, reload=False)]
        ident = GC.G.identity(GC.G.sha256(b"audit-dense_s1_w40"), 1)
        return GC, L, cmds, ident, None, None
    if name == "r_coarse_spike_proj_w40":
        model, idx, node = GR.select_node("coarse:p4_spike_proj")
        L = GR.layer_from_node(model, idx, node, 8, 40)
        wt, group_lanes = GR.shipped_assets(node, L)
        cmds = [dict(g=3, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
                dict(g=0, ty=0, tx=16, th=8, tw=16, pool=1, reload=True),
                dict(g=2, ty=0, tx=32, th=8, tw=8, pool=0, reload=True)]
        ident = GC.G.identity(GC.G.sha256(b"real-r_coarse_spike_proj_w40"), 1)
        return GC, L, cmds, ident, wt, group_lanes
    raise SystemExit("unknown case %r (see --list)" % name)


def main(argv):
    root = os.path.normpath(os.path.join(HERE, "..", ".."))
    args = [a for a in argv[1:]]
    if "--repo-root" in args:
        i = args.index("--repo-root")
        root = os.path.realpath(args[i + 1])
        del args[i:i + 2]
    if args == ["--list"]:
        print("\n".join(case_list(root)))
        return 0
    if len(args) != 2:
        sys.exit(__doc__)
    name, outdir = args
    outdir = os.path.realpath(outdir)
    if outdir == root or outdir.startswith(root + os.sep) or outdir.startswith(os.path.realpath(os.path.join(root, "..")) + os.sep):
        sys.exit("refusing to write inside the package: %s" % outdir)
    GC, L, cmds, ident, wt, group_lanes = build_case(root, name)
    os.makedirs(outdir, exist_ok=True)
    n = GC.emit_case(outdir, L, cmds, ident, wt=wt, group_lanes=group_lanes)
    # DDR image of the input tensor
    mem = R.tensor_bytes(L)
    base = MEM_BASE + 0x1000 + 4 * (sum(map(ord, name)) % 8)          # byte aligned, not page aligned: varies the alignment
    off = base - MEM_BASE
    if off + len(mem) + 64 > MEM_BEATS * 32:
        sys.exit("case %s: tensor of %d bytes does not fit the %d-beat DDR image" % (name, len(mem), MEM_BEATS))
    img = bytearray([0xEE]) * (MEM_BEATS * 32)
    img[off:off + len(mem)] = mem
    lines = ["%064x" % int.from_bytes(bytes(img[32 * b:32 * b + 32]), "little") for b in range(MEM_BEATS)]
    jl = []
    for cd in cmds:
        if cd["reload"]:
            job = R.job_from_layer(L, cd, base)
            cls, why = R.classify(job)
            if cls != "ok":
                sys.exit("case %s: loader job %r is not inside the supported geometry (%s)" % (name, job, why))
            jl.append("%032x" % job.pack())
        else:
            jl.append("%032x" % 0)
    with open(os.path.join(outdir, "jobs.hex"), "w") as f:
        f.write("\n".join(jl) + "\n")
    with open(os.path.join(outdir, "ddr.hex"), "w") as f:
        f.write("\n".join(lines) + "\n")
    with open(os.path.join(outdir, "flow_cfg.hex"), "w") as f:
        f.write("%08x\n%08x\n%08x\n" % (base, MEM_BEATS, len(cmds)))
    print("flow case %s: kind=%d cin=%d cout=%d in=%dx%d cmds=%d reload=%d src_beats=%d exp_pixels=%d tensor=%d B at %#x" %
          (name, L.kind, L.cin, L.cout, L.in_h, L.in_w, len(cmds), sum(1 for c in cmds if c["reload"]),
           n["src_beats"], n["exp_pixels"], len(mem), base))
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
