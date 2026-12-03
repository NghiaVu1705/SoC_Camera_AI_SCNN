#!/usr/bin/env python3
"""node_exec_vectors.py - expected-command vectors of the eits_p10_node_exec testbench (RTL Plan P12-05,
Verification Plan VM-16).

The command patch rule is NOT re-implemented here: every expected record is produced by the package generator
(gen_p10_records.patch_command / patch_proof, the Python reference of Spec D.2 / contract S5.6) from the compiled
program bundle.  This tool only (a) re-orders the 3 939 commands into the order the engine issues them (tile raster
outer, group inner; the generator's own iteration is group-major), (b) writes them as $readmemh files and (c) writes
the per-node table and the compare mask of the overlay fields that node_exec generates itself (identity overlay,
contract W15).

usage: node_exec_vectors.py --program-bundle P --out DIR [--repo-root R]

files written into DIR (one hex number per line):
  nx_cmd.hex     3312 bit  patched command of every command, issue order, conv-like nodes in node order
  nx_proof.hex   2549 bit  patched proof of the same command (patch_proof; the TB reads origin, layout, patch size,
                           words_row, plane_words, materialized channels from it)
  nx_info.hex     128 bit  [7:0] node [15:8] group [31:16] tile index [47:32] tile_y [63:48] tile_x [71:64] tile_h
                           [79:72] tile_w [80] ocr_edge8 [111:96] unit index [127:112] command index in the node
  nx_node.hex      64 bit  per node 0..83: [15:0] first command index (0xFFFF: not a conv-like node) [31:16] commands
                           N [47:32] load units U [55:48] kind [63:56] G
  nx_mask.hex    3312 bit  compare mask of the masked comparison (1 = bit is compared); the cleared fields are the
                           overlay: weight lease/corr_a/corr_b [1703:1576], source_pool [1763], source_generation
                           [1827:1764], output_claim [2188:2157], drain_tag_base [2555:2524]
Prints one summary line "NX-VEC: ..." and exits 0.
"""
import argparse
import os
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import gen_p10_records as G  # noqa: E402

OVERLAY_RANGES = ((1703, 1576), (1763, 1763), (1827, 1764), (2188, 2157), (2555, 2524))


def compare_mask(width=3312):
    full = (1 << width) - 1
    for hi, lo in OVERLAY_RANGES:
        full &= ~(((1 << (hi - lo + 1)) - 1) << lo)
    return full


def build(root, program_bundle):
    bundle = G.read_program_bundle(program_bundle)
    progs = G.parse_layer_programs(root)
    G.verify_program_against_programs(bundle, progs)
    nodes = G.compile_nodes(root, bundle, progs)
    cmds, proofs, infos = [], [], []
    node_rows = []
    for node in nodes:
        if not node["cmd_applicable"]:
            node_rows.append(0xFFFF | (0 << 16))
            continue
        ctx = node["ctx"]
        d = ctx["desc"]
        tiles = G.tile_grid(ctx["kind"], d["H"], d["W"])
        ngrp = d["G"]
        base = len(cmds)
        dw = (ctx["kind"] == G.KIND_DW)
        for ti, t in enumerate(tiles):
            ty, tx, th, tw, edge8 = t
            for g in range(ngrp):
                cmd = G.patch_command(node["cmd"], ctx, g, t)
                proof = G.patch_proof(node["proof"], cmd, ctx)
                ci = len(cmds) - base
                unit = ci if dw else ti
                cmds.append(cmd)
                proofs.append(proof)
                infos.append(node["node"] | (g << 8) | (ti << 16) | (ty << 32) | (tx << 48) | (th << 64) |
                             (tw << 72) | ((1 if edge8 else 0) << 80) | (unit << 96) | (ci << 112))
        ncmd = len(cmds) - base
        units = ncmd if dw else len(tiles)
        node_rows.append(base | (ncmd << 16) | (units << 32) | (ctx["kind"] << 48) | (ngrp << 56))
    return nodes, cmds, proofs, infos, node_rows


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--repo-root", default=os.path.abspath(os.path.join(HERE, "..", "..", "..")))
    ap.add_argument("--program-bundle", required=True)
    ap.add_argument("--out", required=True)
    args = ap.parse_args()
    root = os.path.abspath(args.repo_root)
    nodes, cmds, proofs, infos, node_rows = build(root, args.program_bundle)
    os.makedirs(args.out, exist_ok=True)
    G.write_hex(os.path.join(args.out, "nx_cmd.hex"), cmds, 3312)
    G.write_hex(os.path.join(args.out, "nx_proof.hex"), proofs, 2549)
    G.write_hex(os.path.join(args.out, "nx_info.hex"), infos, 128)
    G.write_hex(os.path.join(args.out, "nx_node.hex"), node_rows, 64)
    G.write_hex(os.path.join(args.out, "nx_mask.hex"), [compare_mask()], 3312)
    conv = sum(1 for n in nodes if n["cmd_applicable"])
    # cross-check against the generator's own iteration (group-major): same set of (node, group, tile) commands
    ref = {}
    for node, g, ti, t, cmd, proof, _release in G.iter_commands(nodes):
        ref[(node["node"], g, ti)] = (cmd, proof)
    mine = {}
    for cmd, proof, info in zip(cmds, proofs, infos):
        mine[(info & 0xFF, (info >> 8) & 0xFF, (info >> 16) & 0xFFFF)] = (cmd, proof)
    if ref != mine:
        sys.exit("NX-VEC: FAIL the re-ordered commands differ from gen_p10_records.iter_commands")
    print("NX-VEC: %d nodes (%d conv-like), %d commands in issue order (tile raster outer, group inner), equal to the %d of "
          "gen_p10_records.iter_commands -> %s" % (len(nodes), conv, len(cmds), len(ref), args.out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
