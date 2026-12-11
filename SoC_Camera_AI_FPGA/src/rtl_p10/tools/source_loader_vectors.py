#!/usr/bin/env python3
"""source_loader_vectors.py - stimulus and expected data of tb_eits_p10_source_loader (VM-15).

usage: python3 -B source_loader_vectors.py --repo-root DIR --program-bundle FILE --out DIR
                                           [--extra N] [--seed S] [--limit N] [--max-wp 40] [--per-node K]

Writes below --out (nothing else, never into the package):
  sl_jobs.txt      one job per line, all fields hexadecimal:
                   idx node ustart layout nchan cbase hp wp oy ox in_h in_w src_base seed
                   words sig nreq nbeats rsig tmodel tbound tmodel8 tbound8 class
                   (class: 0 DENSE_S8, 1 DENSE_S1, 2 DW s1, 3 DW s2, 4 STEM_RGB, 5 STEM_GRAY, 6 OCR16, 7 OCR8, 8 synthetic)
                   * the 2,296 real pool loads of the 3,939 commands of the 84-node program
                     (node ascending, tile raster, groups of a DW tile inner = node_exec
                     order; ustart = first load of a node) followed by --extra synthetic
                     edge-case loads (random geometry, source alignment 0..31, left pad 0..2,
                     rows/columns outside the plane, wp up to 40, all layouts);
                   * words/sig: number of pool words and the sum of mix64 word signatures of
                     the expected pool image (Spec D.12, source_loader_ref.pool_image);
                   * nreq/nbeats/rsig: number of DDR requests, of beats and the chained
                     signature of the (aligned address, beats) sequence in issue order;
                   * tmodel: cycle model of the lane-bound slot loader (LAT 12, commit 2);
                     tbound: acceptance bound = 1.05 * (maximum of tmodel over the layout
                     class, DW split by stride), STEM_RGB capped at 312 (contract S3.2/S8);
                     extra loads: 1.05 * tmodel + 4;  tmodel8/tbound8: the same for SLOTS=8.
  sl_selftest.txt  'D seed addr byte' triples of the synthetic DDR and 'M x mix64(x)' reference words
                   (the testbench checks its Verilog hash functions against them).
  sl_summary.txt   counts per layout and totals (for the run log).
"""
import argparse
import math
import os
import random
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import source_loader_ref as R  # noqa: E402


CLASS_CODE = {"DENSE_S8": 0, "DENSE_S1": 1, "DW s1": 2, "DW s2": 3, "STEM_RGB": 4, "STEM_GRAY": 5,
              "OCR16": 6, "OCR8": 7, "EXTRA": 8}


def classify(job, g):
    key = R.LAYOUT_NAME[job["layout"]]
    if job["layout"] == 2:
        key += " s2" if g["sw"] == 2 else " s1"
    return key


def extra_jobs(seed, count, max_wp=40):
    """Synthetic loads: random geometry with exact-model expectations."""
    rng = random.Random(seed)
    out = []
    tries = 0
    node = 1000
    while len(out) < count and tries < 200 * count:
        tries += 1
        lay = rng.choice([0, 0, 0, 1, 2, 2, 2, 3, 4, 5, 6])
        in_h = rng.randint(1, 40)
        in_w = rng.randint(1, 70)
        base = R.HEAP_BASE + 4096 * rng.randint(0, 20) + (rng.randint(0, 31) if rng.random() < 0.8 else 0)
        j = dict(layout=lay, in_h=in_h, in_w=in_w, src_base=base, cbase=0)
        if lay == 0:
            j.update(nchan=rng.choice([1, 2, 3, 7, 8, 9, 12, 16, 17, 24, 40, 64]),
                     hp=rng.randint(1, 8), wp=rng.choice([1, 2, 3, 8, 11, 16, 17, 20, 33, 34, 40, rng.randint(1, 40)]))
        elif lay == 1:
            in_w = 8 * rng.randint(1, 10)
            j.update(in_w=in_w, nchan=rng.choice([1, 8, 9, 16, 24, 64]), hp=rng.randint(1, 8),
                     wp=8 * rng.randint(1, 5))
        elif lay == 2:
            j.update(nchan=rng.randint(1, 12), cbase=rng.choice([0, 12, 24, 96, 120, rng.randint(0, 100)]),
                     hp=rng.choice([3, 6, 9, 10, 17, rng.randint(1, 24)]),
                     wp=rng.choice([3, 4, 6, 10, 18, 33, rng.randint(1, 40)]))
        elif lay in (3, 4):
            j.update(nchan=3 if lay == 3 else 1, hp=17, wp=33)
        else:
            j.update(nchan=rng.choice([128, 128, 16, 40, 9]), hp=1, wp=20 if lay == 5 else 12)
            j["in_h"] = 1
        # origin: padding up to 2 columns on the left, rows/columns partly or fully outside
        if lay == 1:
            j["ox"] = 8 * rng.randint(0, max(0, j["in_w"] // 8))
        else:
            j["ox"] = rng.choice([0, 0, -1, -2, rng.randint(-2, j["in_w"] + 2)])
        j["oy"] = rng.choice([0, -1, -2, rng.randint(-3, j["in_h"] + 2)]) if lay != 5 and lay != 6 else 0
        j["seed"] = R.node_seed(node)
        # legality (the loader faults 0x02 outside): rows per unit < 1024 and <= 2 beats per segment
        wr = ((j["wp"] + 15) // 16) if lay == 1 else ((j["wp"] + 1) // 2)
        if lay != 2:
            planes = (j["nchan"] + 7) // 8
            if planes * j["hp"] * wr > 1024:
                continue
        if j["wp"] > max_wp:
            continue
        reqs, _ = R.segments(j)
        if any(b > 2 for (_l, _py, _c, _a, _n, b) in reqs):
            continue
        out.append(j)
        if len(out) % 6 == 0:
            node += 1
        j["node"] = node
    return out


def tiny_burst(seed, count, node0):
    """Back-to-back loads of one or two segments (the generator is idle again two cycles after
    an accept): stress of the request port, pool alternation and the derived-value pipeline."""
    rng = random.Random(seed)
    out = []
    while len(out) < count:
        lay = rng.choice([0, 0, 1, 2, 2, 3, 4, 5, 6])
        in_w = rng.randint(1, 60)
        j = dict(layout=lay, in_h=rng.randint(1, 12), in_w=in_w, cbase=0,
                 src_base=R.HEAP_BASE + 4096 * rng.randint(0, 9) + rng.randint(0, 255),
                 node=node0 + len(out) // 24)
        j["seed"] = R.node_seed(j["node"])
        if lay == 1:
            j.update(in_w=8 * rng.randint(1, 8), nchan=rng.choice([1, 1, 2]), hp=1, wp=8 * rng.randint(1, 3))
            j["ox"] = 8 * rng.randint(0, j["in_w"] // 8)
        elif lay == 2:
            j.update(nchan=rng.choice([1, 1, 2]), cbase=rng.randint(0, 40), hp=1, wp=rng.randint(1, 20))
            j["ox"] = rng.choice([-2, -1, 0, rng.randint(0, in_w)])
        elif lay in (3, 4):
            j.update(nchan=1, hp=1, wp=rng.randint(1, 33))
            j["ox"] = rng.choice([-1, 0, rng.randint(0, in_w)])
        elif lay in (5, 6):
            j.update(nchan=rng.choice([1, 8]), hp=1, wp=rng.randint(1, 20), in_h=1)
            j["ox"] = rng.choice([-2, 0, rng.randint(0, in_w)])
        else:
            j.update(nchan=rng.choice([1, 1, 2]), hp=1, wp=rng.randint(1, 20))
            j["ox"] = rng.choice([-2, -1, 0, rng.randint(0, in_w)])
        j["oy"] = rng.choice([0, 0, -1, rng.randint(0, j["in_h"] - 1)])
        reqs, _ = R.segments(j)
        if any(b > 2 for (_l, _py, _c, _a, _n, b) in reqs):
            continue
        out.append(j)
    return out


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--repo-root", required=True)
    ap.add_argument("--program-bundle", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--extra", type=int, default=400)
    ap.add_argument("--seed", type=int, default=20261111)
    ap.add_argument("--limit", type=int, default=0, help="limit the number of REAL loads (debug)")
    ap.add_argument("--max-wp", type=int, default=40, help="largest patch width of the synthetic loads (34 for MAXW=17)")
    ap.add_argument("--per-node", type=int, default=0, help="keep only the first K real loads of every node (quick set for Icarus)")
    a = ap.parse_args()
    root = os.path.abspath(a.repo_root)
    out = os.path.abspath(a.out)
    pkg = os.path.dirname(root)
    if out == pkg or out.startswith(pkg + os.sep) or out.startswith(os.path.realpath(pkg) + os.sep):
        sys.exit("source_loader_vectors: refusing to write inside the package: %s" % out)
    os.makedirs(out, exist_ok=True)

    jobs = R.derive_loads(root, a.program_bundle)
    G, nodes = R.load_nodes(root, a.program_bundle)
    if len(jobs) != 2296 and not a.limit:
        sys.exit("source_loader_vectors: %d loads, expected 2296" % len(jobs))
    classes, classes8 = {}, {}
    for j in jobs:
        g = R.node_geometry(nodes[j["node"]])
        j["cls"] = classify(j, g)
        j["tmodel"] = R.t_model(j)
        j["tmodel8"] = R.t_model(j, slots=8)
        classes[j["cls"]] = max(classes.get(j["cls"], 0), j["tmodel"])
        classes8[j["cls"]] = max(classes8.get(j["cls"], 0), j["tmodel8"])
    if a.limit:
        jobs = jobs[:a.limit]
    if a.per_node:
        seen = {}
        keep = []
        for j in jobs:
            c = seen.get(j["node"], 0)
            seen[j["node"]] = c + 1
            if c < a.per_node:
                keep.append(j)
        jobs = keep
    for j in jobs:
        b = int(math.ceil(1.05 * classes[j["cls"]]))
        if j["cls"] == "STEM_RGB":
            b = min(b, 312)
        j["tbound"] = b
        b8 = int(math.ceil(1.05 * classes8[j["cls"]]))
        if j["cls"] == "STEM_RGB":
            b8 = min(b8, 312)
        j["tbound8"] = b8
    nreal = len(jobs)
    ex = extra_jobs(a.seed, a.extra, a.max_wp)
    ex += tiny_burst(a.seed + 1, 96 if a.extra >= 100 else 24, 2000)
    for j in ex:
        j["cls"] = "EXTRA"
        j["tmodel"] = R.t_model(j)
        j["tbound"] = int(math.ceil(1.05 * j["tmodel"])) + 4
        j["tmodel8"] = R.t_model(j, slots=8)
        j["tbound8"] = int(math.ceil(1.05 * j["tmodel8"])) + 4
    jobs += ex

    lines = []
    prev_node = None
    tot_words = tot_req = tot_beats = 0
    cnt = {}
    for idx, j in enumerate(jobs):
        img = R.pool_image(j)
        words = len(img)
        sig = R.image_sig(img)
        nreq, nbeats, rsig = R.req_signature(j)
        ustart = 1 if j["node"] != prev_node else 0
        prev_node = j["node"]
        lines.append("%x %x %x %x %x %x %x %x %04x %04x %x %x %08x %08x %x %016x %x %x %016x %x %x %x %x %x" % (
            idx, j["node"], ustart, j["layout"], j["nchan"], j["cbase"], j["hp"], j["wp"],
            j["oy"] & 0xFFFF, j["ox"] & 0xFFFF, j["in_h"], j["in_w"], j["src_base"], j["seed"],
            words, sig, nreq, nbeats, rsig, j["tmodel"], j["tbound"], j["tmodel8"], j["tbound8"],
            CLASS_CODE[j["cls"]]))
        tot_words += words
        tot_req += nreq
        tot_beats += nbeats
        c = cnt.setdefault(j["cls"], [0, 0, 0, 0])
        c[0] += 1
        c[1] = max(c[1], j["tmodel"])
        c[2] += words
        c[3] += nbeats
    with open(os.path.join(out, "sl_jobs.txt"), "w") as f:
        f.write("\n".join(lines) + "\n")
    with open(os.path.join(out, "sl_selftest.txt"), "w") as f:
        rng = random.Random(7)
        for _ in range(24):
            sd, ad = rng.getrandbits(32), rng.getrandbits(32)
            f.write("D %08x %08x %02x\n" % (sd, ad, R.ddr_byte(sd, ad)))
        for _ in range(8):
            x = rng.getrandbits(64)
            f.write("M %016x %016x\n" % (x, R.mix64(x)))
    with open(os.path.join(out, "sl_summary.txt"), "w") as f:
        f.write("jobs %d (real %d, extra %d incl. tiny bursts) words %d requests %d beats %d\n" %
                (len(jobs), nreal, len(ex), tot_words, tot_req, tot_beats))
        for k, c in sorted(cnt.items()):
            f.write("class %-10s loads %4d max_tmodel %4d words %8d beats %7d\n" % (k, c[0], c[1], c[2], c[3]))
    print(open(os.path.join(out, "sl_summary.txt")).read())
    return 0


if __name__ == "__main__":
    sys.exit(main())
