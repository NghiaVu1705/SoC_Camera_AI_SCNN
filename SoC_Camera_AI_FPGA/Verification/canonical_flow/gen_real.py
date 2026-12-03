#!/usr/bin/env python3
"""Run REAL shipped assets through the canonical engine (Verification plan VC-01b).

Hardware side  : weights/<model>.rows192.bin words exactly as shipped (LEGACY32
                 order) + weights/<model>.params_g12.bin groups (bias/M/SH).
Reference side : OIHW tensors + bias/M/shift from src/model/contract/<model>/
                 params.bin (the un-packed truth), plain conv arithmetic.
Input          : random S8 (or 0/1 for the packed-S1 node) on a small synthetic
                 plane; the golden activations are an external data set (golden_io.py).
A PASS proves that the shipped rows192/params_g12 packing matches the tap
ordering of the canonical source formatters and the weight bank layout.

usage: gen_real.py <case> <outdir>     (case: a key of REAL; env SPLIT=1, EITS_FPGA_ROOT as gen_case.py)
       gen_real.py --selfcheck         node table / node selection / REAL table consistency

Node selection by id: select_node() resolves a global node id (record-bundle order, the
START_NODE numbering: coarse 0.., helmet 47.., plate 60.., ocr 72..), 'model:index' or
'model:name' to (model, local index, layer-program node). A REAL entry is
(node ref, synthetic in_h, in_w, [commands]); build() turns any such entry into the six
hex files through gen_case.emit_case(), so a new node needs one table row, and a full
tile x group sweep or a golden reference only has to supply the command list or the
reference object (see gen_case.py).
"""
import json
import os
import random
import struct
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
sys.dont_write_bytecode = True
import gen_case as GC  # noqa: E402

ROOT = GC.FPGA_ROOT
MODELS = GC.G.MODELS

# case -> (node ref, synthetic in_h, in_w, [commands])
REAL = {
    "r_coarse_stem": ("coarse:stem", 48, 96,
                      [dict(g=0, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
                       dict(g=0, ty=16, tx=32, th=8, tw=16, pool=1, reload=True)]),
    "r_ocr_stem": ("ocr:stem", 32, 64,
                   [dict(g=2, ty=8, tx=16, th=8, tw=16, pool=0, reload=True),
                    dict(g=0, ty=0, tx=0, th=8, tw=16, pool=1, reload=True)]),
    "r_coarse_s2_dw": ("coarse:s2_dw", 32, 64,
                       [dict(g=0, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
                        dict(g=0, ty=8, tx=16, th=8, tw=16, pool=1, reload=True)]),
    "r_ocr_b3_dw": ("ocr:b3_dw", 8, 40,
                    [dict(g=5, ty=0, tx=16, th=4, tw=16, pool=0, reload=True),
                     dict(g=2, ty=0, tx=32, th=4, tw=8, pool=1, reload=True)]),
    "r_coarse_s5_b1_dw": ("coarse:s5_b1_dw", 12, 20,
                          [dict(g=10, ty=8, tx=16, th=4, tw=4, pool=0, reload=True),
                           dict(g=3, ty=0, tx=0, th=8, tw=16, pool=1, reload=True)]),
    "r_coarse_s2_pw": ("coarse:s2_pw", 13, 27,
                       [dict(g=0, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
                        dict(g=1, ty=0, tx=0, th=8, tw=16, pool=0, reload=False)]),
    "r_helmet_b4_pw": ("helmet:b4_pw", 12, 12,
                       [dict(g=7, ty=0, tx=0, th=8, tw=12, pool=0, reload=True),
                        dict(g=2, ty=8, tx=0, th=4, tw=12, pool=1, reload=True)]),
    "r_coarse_s5_b1_pw1": ("coarse:s5_b1_pw1", 12, 20,
                           [dict(g=10, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
                            dict(g=4, ty=8, tx=16, th=4, tw=4, pool=1, reload=True)]),
    "r_ocr_context": ("ocr:context_1x5", 1, 40,
                      [dict(g=10, ty=0, tx=16, th=1, tw=16, pool=0, reload=True),
                       dict(g=3, ty=0, tx=32, th=1, tw=8, pool=1, reload=True,
                            edge8=True)]),
    "r_coarse_vehicle_head": ("coarse:vehicle_head", 8, 16,
                              [dict(g=0, ty=0, tx=0, th=8, tw=16, pool=0, reload=True)]),
    "r_coarse_spike_proj": ("coarse:p4_spike_proj", 8, 27,
                            [dict(g=3, ty=0, tx=0, th=8, tw=16, pool=0, reload=True),
                             dict(g=0, ty=0, tx=16, th=8, tw=11, pool=1, reload=True)]),
}
# layer-program node class -> conv command kind (all six classes of the 70 conv nodes)
KIND = {"stem_3x3": GC.STEM, "depthwise_3x3": GC.DW, "pointwise_1x1": GC.DENSE,
        "dense_1x5_context": GC.OCR, "head_1x1_raw_s32": GC.DENSE,
        "spike_projection_1x1_S1": GC.DENSE}
CONV_KINDS = ("DENSE", "DENSE_S1", "DW", "STEM", "OCR")

_PROGRAMS = {}


def load_program(model):
    if model not in _PROGRAMS:
        with open(os.path.join(ROOT, "src/model/layer_programs/layer_program_%s.json" % model)) as f:
            _PROGRAMS[model] = json.load(f)
    return _PROGRAMS[model]


def node_table():
    """[(global id, model, local index, node name)] in record-bundle order."""
    out = []
    for model in MODELS:
        for i, n in enumerate(load_program(model)["nodes"]):
            out.append((len(out), model, i, n["name"]))
    return out


def select_node(ref):
    """Resolve a node reference to (model, local index, node dict). ref is a global node id
    (int or digit string), or 'model:index' / 'model:name'."""
    table = node_table()
    if isinstance(ref, int) or str(ref).isdigit():
        gid = int(ref)
        if not 0 <= gid < len(table):
            raise KeyError("node id %d outside 0..%d" % (gid, len(table) - 1))
        _, model, idx, _ = table[gid]
    else:
        model, _, local = str(ref).partition(":")
        if model not in MODELS or not local:
            raise KeyError("node reference %r is not an id, model:index or model:name" % (ref,))
        hits = [t for t in table if t[1] == model and (t[3] == local or str(t[2]) == local)]
        if len(hits) != 1:
            raise KeyError("node reference %r matches %d nodes" % (ref, len(hits)))
        idx = hits[0][2]
    return model, idx, load_program(model)["nodes"][idx]


def _tensor(pbin, node, key, fmt_char, size):
    ent = node["params"][key]
    blob = pbin[ent["params_bin_offset"]:ent["params_bin_offset"] + ent["nbytes"]]
    return list(struct.unpack("<%d%s" % (ent["nbytes"] // size, fmt_char), blob))


def layer_from_node(model, idx, node, in_h, in_w):
    """GC.Layer carrying the un-packed OIHW weights, bias, M and shift of a real node
    (src/model/contract/<model>/params.bin) and random activations."""
    with open(os.path.join(ROOT, "src/model/contract/%s/params.bin" % model), "rb") as f:
        pbin = f.read()
    geo = node["geometry"]
    cls = node["class"]
    kind = KIND[cls]
    cout = geo["cout"]
    cin = geo["cin_per_group"] if kind != GC.DW else cout
    kh, kw = geo["kernel_hw"]
    sh, sw = geo["stride_hw"]
    pt, pb, pl, pr = geo["padding_tblr"]
    raw = cls == "head_1x1_raw_s32"
    rng = random.Random(4242 + idx)
    L = GC.Layer(rng, kind, cin, cout, in_h, in_w, kh, kw, sh, sw, pt, pb, pl, pr,
                 relu=node["activation"] == "relu", gray=(kind == GC.STEM and cin == 1),
                 fmt=1 if raw else 0, packed=cls == "spike_projection_1x1_S1")
    w = _tensor(pbin, node, "weights", "b", 1)
    assert node["params"]["weights"]["layout"] == "OIHW"
    o, i, hh, ww_ = node["params"]["weights"]["shape"]
    assert o == cout and hh == kh and ww_ == kw, node["params"]["weights"]["shape"]
    if kind == GC.DW:
        assert i == 1
        L.W = [[[w[(oc * kh + ky) * kw + kx] for kx in range(kw)]
                for ky in range(kh)] for oc in range(cout)]
    else:
        assert i == cin
        L.W = [[[[w[((oc * cin + ic) * kh + ky) * kw + kx] for kx in range(kw)]
                 for ky in range(kh)] for ic in range(cin)] for oc in range(cout)]
    L.bias = _tensor(pbin, node, "bias", "i", 4)
    if not raw:
        L.M = _tensor(pbin, node, "multipliers", "I", 4)
        L.SH = _tensor(pbin, node, "shifts", "B", 1)
    assert L.K == node["packing"]["rows192"]["K"], (L.K, node["packing"]["rows192"])
    assert L.G == node["packing"]["rows192"]["G"]
    return L


def shipped_assets(node, L):
    """Hardware side of a real node, untouched: LEGACY32 weight words of rows192.bin and
    the params_g12 group records, as (words, g -> (bias, M, shift) of the 12 lanes)."""
    r = node["packing"]["rows192"]
    with open(os.path.join(ROOT, r["file"]), "rb") as f:
        rows_blob = f.read()[r["offset_bytes"]:r["offset_bytes"] + r["nbytes"]]
    assert len(rows_blob) == 192 * L.G * L.K
    wt = list(struct.unpack("<%dI" % (len(rows_blob) // 4), rows_blob))
    g12 = node["packing"]["params_g12"]
    with open(os.path.join(ROOT, g12["file"]), "rb") as f:
        g12_blob = f.read()[g12["offset_bytes"]:g12["offset_bytes"] + g12["nbytes"]]
    groups = []
    for g in range(L.G):
        rec = struct.unpack("<36I", g12_blob[144 * g:144 * g + 144])
        groups.append((rec[0:12], rec[12:24], rec[24:36]))

    def group_lanes(g):
        hb, hm, hs = groups[g]
        for lane in range(12):
            if 12 * g + lane >= L.cout:
                assert hb[lane] == 0 and hm[lane] == 0 and hs[lane] == 0
        return [GC.G.signed(v, 32) for v in hb], list(hm), list(hs)

    return wt, group_lanes


def build(name, outdir):
    """Generate the six hex files of one REAL case; returns the log line."""
    ref, in_h, in_w, cmds = REAL[name]
    model, idx, node = select_node(ref)
    L = layer_from_node(model, idx, node, in_h, in_w)
    wt, group_lanes = shipped_assets(node, L)
    ident = GC.G.identity(GC.G.sha256(("real-" + name).encode()), 1)
    n = GC.emit_case(outdir, L, cmds, ident, wt=wt, group_lanes=group_lanes)
    vals = []
    for line in n["exp_lines"]:
        v = int(line, 16)
        vals += [(v >> (32 * lane)) & 0xFFFFFFFF for lane in range(12)]
    return ("real %s: %s/%s class=%s kind=%d cin=%d cout=%d k=%dx%d s=%d,%d pad=%s "
            "G=%d K=%d rows=%d relu=%s fmt=%d distinct_exp=%d"
            % (name, model, node["name"], node["class"], L.kind, L.cin, L.cout, L.kh, L.kw,
               L.sh, L.sw, [L.pt, L.pb, L.pl, L.pr], L.G, L.K, L.G * L.K, L.relu, L.fmt,
               len(set(vals))))


def selfcheck():
    """Consistency of the node table, node selection and the REAL table (no simulation)."""
    checks = errors = 0

    def ok(cond, what):
        nonlocal checks, errors
        checks += 1
        if not cond:
            errors += 1
            print("  FAIL: %s" % what)

    table = node_table()
    ok(len(table) == GC.G.NODE_COUNT == 84, "84 nodes in the four layer programs (got %d)" % len(table))
    bases = [next(t[0] for t in table if t[1] == m) for m in MODELS]
    ok(bases == [0, 47, 60, 72], "START_NODE bases 0/47/60/72 (got %r)" % bases)
    conv = 0
    for gid, model, idx, nname in table:
        m2, i2, node = select_node(gid)
        ok((m2, i2) == (model, idx) and node["name"] == nname and node["index"] == idx,
           "id %d resolves to %s:%d" % (gid, model, idx))
        ok(select_node("%s:%s" % (model, nname))[:2] == (model, idx), "%s:%s by name" % (model, nname))
        ok(select_node("%s:%d" % (model, idx))[:2] == (model, idx), "%s:%d by index" % (model, idx))
        fe = node.get("executes_on", {}).get("full_engine", {})
        if fe.get("kind") in CONV_KINDS and fe.get("command_plan") is not None:
            conv += 1
            ok(node["class"] in KIND, "%s:%s conv class %s has a command kind" % (model, nname, node["class"]))
    ok(conv == 70, "70 conv nodes with a command plan (got %d)" % conv)
    for bad in (84, "84", "coarse:nosuch", "nomodel:0", "coarse:", "coarse"):
        try:
            select_node(bad)
        except KeyError:
            ok(True, "bad reference %r rejected" % (bad,))
        else:
            ok(False, "bad reference %r accepted" % (bad,))
    for name, (ref, _, _, cmds) in sorted(REAL.items()):
        model, idx, node = select_node(ref)
        ok(node["class"] in KIND, "%s: %s class %s" % (name, ref, node["class"]))
        ok(all(0 <= cd["g"] < node["packing"]["rows192"]["G"] for cd in cmds), "%s: group index within G" % name)
    print("GEN_REAL selfcheck: %s checks=%d errors=%d" % ("PASS" if errors == 0 else "FAIL", checks, errors))
    return 0 if errors == 0 else 1


def main(argv):
    if len(argv) == 2 and argv[1] == "--selfcheck":
        sys.exit(selfcheck())
    if len(argv) != 3 or argv[1] not in REAL:
        sys.exit("usage: gen_real.py <%s> <outdir> | --selfcheck" % "|".join(sorted(REAL)))
    print(build(argv[1], argv[2]))


if __name__ == "__main__":
    main(sys.argv)
