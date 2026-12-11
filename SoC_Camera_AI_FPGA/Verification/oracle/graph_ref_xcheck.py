#!/usr/bin/env python3
"""graph_ref_xcheck.py - cross-check of the oracle's program / tile / group view against a generated
P10 bundle (VN-10 <-> CR-P0-05, R-EX-04).

Input: the output directory of the two generators (firmware/target/ae350_smoke/tools/
gen_p10_program.py and src/rtl_p10/tools/gen_p10_records.py --commands-hex), i.e.
    DIR/program.map.json            84 descriptors / parameter-table rows, model table
    DIR/hex/cmds_index.hex          3939 commands: 128 bit, [7:0] node [15:8] group [31:16] tile index
                                    [47:32] tile_y [63:48] tile_x [71:64] tile_h [79:72] tile_w [80] edge8
The oracle derives the same facts from the layer programs and the weights, independently:
descriptor shape / K / G / tile count / dependencies / flags / op / profile, ADD (M, SH) words
(CR-P0-14), weight row and parameter bases, the model table, and the full command set (node, group,
tile index, tile origin and size, ocr_edge8).  The command ORDER of cmds_index.hex is classified:
it must equal one of the two orders of graph_ref (group-major or tile-major).
Last line: 'GRAPH_REF_XCHECK: PASS checks=N errors=0'.
"""
import json
import os
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import graph_ref as gr                       # noqa: E402
import graph_ref_ops as ops                  # noqa: E402
import graph_ref_prog as prog                # noqa: E402

np = ops.np

OP_OF = {"conv2d": 0, "add_requant_align": 1, "recurrent_lif": 2, "mean_fixed_6x6": 3, "height_mean_fixed2": 3,
         "nearest_upsample2x": 4, "conv2d_spike_accumulate": 5}
PROFILE_OF_KIND = {"STEM": 2, "DW": 1, "DENSE": 0, "DENSE_S1": 0, "OCR": 3, "ADD": 4, "LIF": 0, "UP2X": 7,
                   "MEAN36": 5, "MEAN2": 6}
F_RELU, F_SKIP, F_PACKED, F_SH2, F_SW2, F_GRAY, F_FIRST, F_LAST = [1 << i for i in range(8)]


def decode_index(line):
    v = int(line, 16)
    return (v & 0xFF, (v >> 8) & 0xFF, (v >> 16) & 0xFFFF, (v >> 32) & 0xFFFF, (v >> 48) & 0xFFFF,
            (v >> 64) & 0xFF, (v >> 72) & 0xFF, (v >> 80) & 1)


def run_xcheck(bundle_dir, root=None, say=print, label="GRAPH_REF_XCHECK"):
    """Returns (rc, Check); rc 0 PASS / 1 FAIL / 3 BLOCKED (bundle files absent)."""
    c = prog.Check(say)
    mp = os.path.join(bundle_dir, "program.map.json")
    ix = os.path.join(bundle_dir, "hex", "cmds_index.hex")
    for f in (mp, ix):
        if not os.path.isfile(f):
            say("BLOCKED: %s not found (run the generators first)" % f)
            say("%s: BLOCKED" % label)
            return 3, c
    with open(mp, "r") as f:
        pmap = json.load(f)
    with open(ix, "r") as f:
        index_lines = f.read().split()
    program = gr.load_program(root, "contract")
    try:
        return _xcheck(c, pmap, index_lines, program, say, label)
    except (KeyError, TypeError, IndexError) as e:         # a changed bundle format is a failure, not a crash
        c.ok(False, "bundle format not understood: %s: %s" % (type(e).__name__, e))
        say("%s: FAIL checks=%d errors=%d" % (label, c.checks, c.errors))
        return 1, c


def _xcheck(c, pmap, index_lines, program, say, label):
    """The checks proper (run_xcheck wraps them against format changes of the generators)."""
    nodes = program.nodes
    gid_of = dict(((n.model, n.name), n.gid) for n in nodes)

    # ---- descriptors / parameter table rows
    c.ok(pmap["node_count"] == 84 and len(pmap["nodes"]) == 84, "program.map.json has 84 nodes")
    for n, d in zip(nodes, pmap["nodes"]):
        tag = "%s:%s" % (n.model, n.name)
        m = program.model(n.model)
        c.ok(d["id"] == n.gid and d["model"] == n.model and d["name"] == n.name, "%s identity (id %d)" % (tag, n.gid))
        c.ok((d["C"], d["H"], d["W"]) == n.out_shape, "%s C/H/W %r" % (tag, n.out_shape))
        c.ok((d["Cin"], d["in_H"], d["in_W"]) == n.in_shape, "%s Cin/in_H/in_W %r" % (tag, n.in_shape))
        want_k, want_g = (n.K, n.G) if n.is_conv else (1, 1)
        c.ok((d["K"], d["G"]) == (want_k, want_g), "%s K/G = %d/%d" % (tag, want_k, want_g))
        c.ok(d["tiles"] == (len(n.tiles) if n.is_conv else 1), "%s tile_count %d" % (tag, len(n.tiles) if n.is_conv else 1))
        deps = [gid_of[(n.model, t)] if t != "input" else 255 for t in n.inputs] + [255, 255]
        c.ok((d["dep_a"], d["dep_b"]) == (deps[0], deps[1]), "%s dep_node_a/b = %d/%d" % (tag, deps[0], deps[1]))
        op = 6 if n.is_head else OP_OF[n.op]
        c.ok(d["op"] == op and d["profile"] == PROFILE_OF_KIND[n.kind], "%s op %d / profile %d" % (tag, op, PROFILE_OF_KIND[n.kind]))
        fl = 0
        if n.is_conv:
            fl |= F_RELU if n.relu else 0
            fl |= F_PACKED if n.kind == "DENSE_S1" else 0
            fl |= F_SH2 if (n.depthwise and n.sh == 2) else 0
            fl |= F_SW2 if (n.depthwise and n.sw == 2) else 0
            fl |= F_GRAY if (n.kind == "STEM" and n.in_shape[0] == 1) else 0
        elif n.kind in ("LIF", "MEAN36", "MEAN2", "UP2X"):
            fl |= F_SKIP
        fl |= F_FIRST if n.idx == 0 else 0
        fl |= F_LAST if n.idx == len(m.nodes) - 1 else 0
        c.ok(d["flags"] == fl, "%s flags 0x%02X (got 0x%02X)" % (tag, fl, d["flags"]))
        c.ok(d["next"] == (n.gid + 1 if n.idx < len(m.nodes) - 1 else 255), "%s next_node" % tag)
        if n.is_conv:
            r, pg = n.raw["packing"]["rows192"], n.raw["packing"]["params_g12"]
            c.ok(d["weight_base"] == r["offset_bytes"] // 192 and d["weight_rows"] == n.G * n.K == r["rows"],
                 "%s weight_row_base %d / weight_rows %d" % (tag, r["offset_bytes"] // 192, n.G * n.K))
            c.ok(d["param_base"] == pg["offset_bytes"] // 16, "%s param_base %d" % (tag, pg["offset_bytes"] // 16))
            c.ok((d["kh"], d["kw"], d["stride_h"], d["stride_w"], d["pad_top"], d["pad_left"]) ==
                 (n.kh, n.kw, n.sh, n.sw, n.pt, n.pl), "%s kernel / stride / pad geometry" % tag)
            w2 = (d["weight_base"] & 0x3FF) | ((d["weight_rows"] & 0x3FF) << 10) | ((d["param_base"] & 0xFFF) << 20)
            c.ok(d["param_words"][2] == w2, "%s parameter word 2 = {param_base, weight_rows, weight_row_base}" % tag)
            c.ok(d["param_words"][0] == (n.in_shape[0] & 0xFF) | ((n.sh & 0xF) << 8) | ((n.sw & 0xF) << 12) |
                 ((n.pt & 0xFF) << 16) | ((n.pl & 0xFF) << 24), "%s parameter word 0 (Cin, strides, pads)" % tag)
            c.ok(d["param_words"][1] == (n.in_shape[1] & 0x3FF) | ((n.in_shape[2] & 0x3FF) << 10) |
                 ((n.kh & 0xF) << 20) | ((n.kw & 0xF) << 24), "%s parameter word 1 (in_H, in_W, kh, kw)" % tag)
        if n.kind == "ADD":
            ma, sa, mb, sb = n.add_params()
            c.ok((d["add_m_a"], d["add_sh_a"], d["add_m_b"], d["add_sh_b"]) == (ma, sa, mb, sb),
                 "%s ADD legs (M_a,SH_a,M_b,SH_b) = (%d,%d,%d,%d)" % (tag, ma, sa, mb, sb))
            w0, w1 = n.add_param_words()
            c.ok(d["param_words"][0] == w0 and d["param_words"][1] == w1,
                 "%s ADD parameter words 0/1 = {SH,M} of branch a/b (CR-P0-14)" % tag)
        c.ok(d["tensor_bytes"] == (0 if n.is_head else n.raw["output_bytes"] if n.out_dtype != "|u1" else int(np.prod(n.out_shape))),
             "%s tensor_bytes %s" % (tag, d["tensor_bytes"]))

    # ---- model table
    rows_before = 0
    for entry in pmap["models"]:
        m = program.model(entry["name"])
        rows = sum(n.G * n.K for n in m.nodes if n.is_conv)
        c.ok(entry["start_node"] == m.start_node == entry["node_first"] and entry["node_count"] == len(m.nodes),
             "model %s start node %d / %d nodes" % (entry["name"], m.start_node, len(m.nodes)))
        c.ok(entry["weight_rows"] == rows and entry["wrow_base"] == rows_before,
             "model %s weight rows %d at row base %d (CR-P0-10 WROW_BASE)" % (entry["name"], rows, rows_before))
        rows_before += rows
    c.ok(rows_before == 2040, "four models carry 2040 weight rows (RTL Plan: 97920 LEGACY32 cycles) got %d" % rows_before)

    # ---- the weight stage image of the bundle (rows192 | params_g12 | lif cfg) vs the oracle's packers
    import hashlib
    rows_img = b"".join(n.rows192() for mname in gr.MODELS for n in program.model(mname).nodes if n.is_conv)
    par_img = b"".join(n.params_g12() for mname in gr.MODELS for n in program.model(mname).nodes if n.is_conv)
    lif_node = program.model("coarse").node("p4_lif")
    lif_img = prog.pack_lif_cfg2944(lif_node.p["lif_mc"], lif_node.p["lif_sc"], lif_node.p["lif_thr"])
    secs = dict((s_["index"], s_) for s_ in pmap["sections"])
    for idx, name, img in ((2, "rows192", rows_img), (3, "params_g12", par_img), (4, "lif_cfg2944", lif_img)):
        c.ok(secs[idx]["bytes"] == len(img) and secs[idx]["sha256"] == hashlib.sha256(img).hexdigest(),
             "bundle weight-stage section %d (%s): %d B, SHA-256 == oracle packers (OIHW weights -> rows192 / params_g12 / lif)"
             % (idx, name, len(img)))
    stage = pmap["stage"]
    lif_off = (len(rows_img) + len(par_img) + 63) // 64 * 64             # LIF cfg is 64 B aligned
    c.ok(stage["rows_off"] == 0 and stage["params_off"] == len(rows_img) and stage["lif_off"] == lif_off == 0x6E140,
         "stage offsets rows 0 / params %d / lif %d = 0x%X (Spec R-EX-08: weight stage + 0x6E140)" % (len(rows_img), lif_off, lif_off))
    par_before = 0
    for entry, spec_wparam in zip(pmap["models"], (0x5FA00, 0x67140, 0x694B0, 0x6B3A0)):    # INTERFACE.md WPARAM_BASE
        m = program.model(entry["name"])
        mpar = sum(n.G * 144 for n in m.nodes if n.is_conv)
        c.ok(entry["param_bytes"] == mpar and entry["param_offset"] == par_before and
             entry["weight_offset"] == entry["wrow_base"] * 192 and
             entry["wparam_base"] == len(rows_img) + par_before == spec_wparam,
             "model %s params %d B at stage offset %d, weight offset %d, WPARAM_BASE 0x%X (CR-P0-10)"
             % (entry["name"], mpar, par_before, entry["weight_offset"], entry["wparam_base"]))
        par_before += mpar

    # ---- command set and order
    mine = {}
    seq_tile, seq_group = [], []
    for order, seq in (("tile_outer", seq_tile), ("group_outer", seq_group)):
        for m in program.models.values():
            for n in m.nodes:
                for cmd in n.commands(order):
                    t = cmd.tile
                    seq.append((n.gid, cmd.g, cmd.ti, t.ty, t.tx, t.th, t.tw, 1 if t.edge8 else 0))
    for k in seq_tile:
        mine[k] = 1
    gen = [decode_index(x) for x in index_lines]
    c.ok(len(gen) == len(index_lines) == 3939 == len(seq_tile) == len(seq_group), "command count %d == 3939" % len(gen))
    c.ok(len(set(gen)) == len(gen) and set(gen) == set(mine),
         "generator command set == oracle (node, group, tile index, tile y/x/h/w, edge8): %d common, %d only generator, %d only oracle"
         % (len(set(gen) & set(mine)), len(set(gen) - set(mine)), len(set(mine) - set(gen))))
    if gen == seq_group:
        order = "group-major (node, group, tile raster)"
    elif gen == seq_tile:
        order = "tile-major (node, tile raster, group)"
    else:
        order = None
    c.ok(order is not None, "cmds_index.hex order is one of the two oracle orders")
    say("xcheck: cmds_index.hex order is %s; the oracle default is tile-outer / group-inner (Spec R-EX-04, P12-05)" % order)
    say("xcheck: %d descriptors, %d commands, %d weight rows compared" % (len(pmap["nodes"]), len(gen), rows_before))
    verdict = "PASS" if c.errors == 0 and c.checks > 0 else "FAIL"
    say("%s: %s checks=%d errors=%d" % (label, verdict, c.checks, c.errors))
    return (0 if verdict == "PASS" else 1), c


if __name__ == "__main__":
    if len(sys.argv) != 2:
        print("usage: graph_ref_xcheck.py <bundle-dir>")
        sys.exit(2)
    sys.exit(run_xcheck(sys.argv[1])[0])
