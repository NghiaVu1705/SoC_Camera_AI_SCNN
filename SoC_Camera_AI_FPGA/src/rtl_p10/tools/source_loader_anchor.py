#!/usr/bin/env python3
"""source_loader_anchor.py - independent anchor of the source loader reference (VM-15).

Compares the pool word placement implemented in source_loader_ref.pool_image() (written
from Spec D.12) with the placement of Verification/canonical_flow/gen_case.py
Layer.src_image(), the model that drives the UNMODIFIED canonical hub/tile controller
bit-exactly in the canonical-flow harness, on every command of the 21 audit cases
(10 synthetic gen_case cases + 11 gen_real cases with the shipped weights/shapes).

usage: python3 -B source_loader_anchor.py [--repo-root DIR]
prints 'ANCHOR: PASS checks=N errors=0' (exit 0) or 'ANCHOR: FAIL ...' (exit 1).
Reads the package only; writes nothing.
"""
import argparse
import os
import random
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import source_loader_ref as R  # noqa: E402


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo-root", default=os.path.normpath(os.path.join(HERE, "..", "..", "..")))
    a = ap.parse_args()
    root = os.path.abspath(a.repo_root)
    os.environ["EITS_FPGA_ROOT"] = root
    sys.path.insert(0, os.path.join(root, "Verification", "canonical_flow"))
    import gen_case as GC  # noqa: E402
    import gen_real as GR  # noqa: E402

    checks = errors = 0
    layers = []
    for name in sorted(GC.CASES):
        rng = random.Random(20261111 + sum(map(ord, name)))
        L, cmds = GC.CASES[name](rng)
        layers.append((name, L, cmds))
    for name in sorted(GR.REAL):
        ref, in_h, in_w, cmds = GR.REAL[name]
        model, idx, node = GR.select_node(ref)
        L = GR.layer_from_node(model, idx, node, in_h, in_w)
        layers.append((name, L, cmds))

    for name, L, cmds in layers:
        for ci, cd in enumerate(cmds):
            tw, th = cd["tw"], cd["th"]
            hp = (th - 1) * L.sh + L.kh
            wp = (tw - 1) * L.sw + L.kw
            if L.kind == GC.DENSE:
                layout, nchan, cbase = (1 if L.packed else 0), L.cin, 0
            elif L.kind == GC.DW:
                layout, cbase = 2, 12 * cd["g"]
                nchan = min(12, L.cout - cbase)
            elif L.kind == GC.STEM:
                layout, nchan, cbase = (4 if L.gray else 3), L.cin, 0
            else:
                layout, nchan, cbase = (6 if cd.get("edge8") else 5), L.cin, 0
            job = dict(layout=layout, nchan=nchan, cbase=cbase, hp=hp, wp=wp,
                       oy=cd["ty"] * L.sh - L.pt, ox=cd["tx"] * L.sw - L.pl,
                       in_h=L.in_h, in_w=L.in_w, src_base=0, seed=0,
                       fetch8=lambda c, y, x, L=L: L.x(c, y, x), fetch1=lambda c, y, x, L=L: L.x(c, y, x))
            mine = R.pool_image(job)
            anchor = L.src_image(cd["g"], cd["ty"], cd["tx"], cd["th"], cd["tw"])
            checks += 1
            if mine != anchor:
                errors += 1
                diff = [(k, mine.get(k), anchor.get(k)) for k in sorted(set(mine) | set(anchor))
                        if mine.get(k) != anchor.get(k)]
                print("ANCHOR: MISMATCH %s cmd%d layout %d: %d of %d words differ, first %r" %
                      (name, ci, layout, len(diff), len(anchor), diff[:3]))
            else:
                print("ANCHOR: %-22s cmd%d layout %d %-9s words %5d identical (set equality, zero words included)" %
                      (name, ci, layout, R.LAYOUT_NAME[layout], len(anchor)))
    print("ANCHOR: %s checks=%d errors=%d" % ("PASS" if errors == 0 and checks > 0 else "FAIL", checks, errors))
    return 0 if errors == 0 and checks > 0 else 1


if __name__ == "__main__":
    sys.exit(main())
