#!/usr/bin/env python3
"""graph_ref_negative.py - negative controls of the graph oracle self-check (VN-10).

A self-check that cannot fail proves nothing.  Every control below corrupts ONE thing in memory
(never a file of the package or of the golden directory), runs the same comparison code as
`graph_ref.py check`, and requires that

  * the comparison FAILS,
  * the FIRST mismatch is reported at the right node and with the right kind (acc / out / state),
  * the reported element (c, y, x) and the values got / exp equal an independent prediction made
    from first principles (scalar reference or plain arithmetic on the golden tensors).

Controls (NEG-nn):
  01 one weight bit flipped (dense node)          06 one input sample changed (coarse stem)
  02 one bias bit flipped (depthwise node)        07 one LIF state cell flipped (warm frame)
  03 one requant shift changed (acc ok, out bad)  08 one EXPECTED value corrupted (out and acc)
  04 ADD leg multiplier changed                   09 golden file bytes altered / truncated / missing
  05 one LIF threshold changed                    10 package file altered / missing (SHA-256 lists)
  11 tile grid with a missing / duplicated tile   12 kernel mutants: RNE half-up caught by the golden,
                                                     and by the scalar-reference unit tests (requant,
                                                     ADD ties, LIF leak, conv padding order, MEAN36)
  13 (with a bundle) generated bundle corrupted: descriptor field, ADD word, weight-stage hash, a
     missing / altered / swapped command: the bundle cross-check must fail each time
The golden data pins the round-half-UP mutant (one exact tie in 9 cases) but not round-half-DOWN: that
coverage gap is reported as a note.  Last line: 'GRAPH_REF_NEG: PASS controls=N errors=0'.
"""
import os
import shutil
import sys
import tempfile

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import graph_ref as gr                       # noqa: E402
import graph_ref_golden as G                 # noqa: E402
import graph_ref_ops as ops                  # noqa: E402
import graph_ref_prog as prog                # noqa: E402
import graph_ref_selftest as ST              # noqa: E402
import requant_scalar_reference as RQ        # noqa: E402
import lif_scalar_reference as LF            # noqa: E402

gio = G.gio
np = ops.np


class Neg(object):
    def __init__(self, say):
        self.say = say
        self.controls = 0
        self.errors = 0

    def control(self, name, ok, detail):
        self.controls += 1
        if not ok:
            self.errors += 1
        self.say("NEG-%s: %s %s" % (name, "DETECTED" if ok else "NOT DETECTED / WRONG REPORT", detail))
        return ok


def _s8(v):
    v &= 0xFF
    return v - 256 if v > 127 else v


def _s16(v):
    v &= 0xFFFF
    return v - 65536 if v > 32767 else v


def _first(model, case, data, **kw):
    """Run the chained comparison quietly; return (first mismatch record or None, run)."""
    run = G.Run(quiet=True)
    G.chained(run, model, case, data, **kw)
    return run.first(), run


def _desc(rec):
    if rec is None:
        return "no mismatch"
    return "first mismatch node=%s %s c=%d y=%d x=%d got=%d exp=%d (%d elements differ; %s)" % (
        rec["node"].name, rec["what"], rec["c"], rec["y"], rec["x"], rec["got"], rec["exp"], rec["nbad"], rec["loc"])


def _matches(rec, node, what, c, y, x, got, exp):
    return (rec is not None and rec["node"].name == node and rec["what"] == what and
            (rec["c"], rec["y"], rec["x"]) == (c, y, x) and rec["got"] == got and rec["exp"] == exp)


# ----------------------------------------------------------------------------------- controls
def neg_weight(ctx, neg):
    program, data, case = ctx["program"], ctx["data"], ctx["cases"][("helmet", "case00")]
    model = program.model("helmet").clone()
    node = model.node("b4_pw")
    x = data.node_out(case, node.inputs[0])                              # int8 [64,12,12]
    ic = int(np.argmax((x != 0).reshape(x.shape[0], -1).sum(axis=1)))
    oc = 37 % node.cout
    old = int(node.p["weights"][oc, ic, 0, 0])
    new = _s8(old ^ 0x40)
    node.p["weights"][oc, ic, 0, 0] = new
    flat = int(np.flatnonzero(x[ic].reshape(-1))[0])
    y0, x0 = divmod(flat, x.shape[2])
    exp = int(data.node_acc(case, node)[oc, y0, x0])
    got = exp + (new - old) * int(x[ic, y0, x0])
    rec, _ = _first(model, case, data)
    neg.control("01", _matches(rec, "b4_pw", "acc", oc, y0, x0, got, exp),
                "helmet/case00 b4_pw w[oc=%d,ic=%d]=%d->%d: %s" % (oc, ic, old, new, _desc(rec)))


def neg_bias(ctx, neg):
    program, data, case = ctx["program"], ctx["data"], ctx["cases"][("plate", "case01")]
    model = program.model("plate").clone()
    node = model.node("b3_dw")
    old = int(node.p["bias"][7])
    new = old ^ 1
    node.p["bias"][7] = new
    exp = int(data.node_acc(case, node)[7, 0, 0])
    rec, _ = _first(model, case, data)
    neg.control("02", _matches(rec, "b3_dw", "acc", 7, 0, 0, exp + (new - old), exp),
                "plate/case01 b3_dw bias[7]=%d->%d: %s" % (old, new, _desc(rec)))


def neg_shift(ctx, neg):
    program, data, case = ctx["program"], ctx["data"], ctx["cases"][("ocr", "case00")]
    model = program.model("ocr").clone()
    node = model.node("b2_pw")
    out = data.node_out(case, node)
    ch = int(np.argmax((out != 0).reshape(out.shape[0], -1).sum(axis=1)))
    old = int(node.p["shift"][ch])
    node.p["shift"][ch] = old + 1
    acc = data.node_acc(case, node)
    mult = int(node.p["mult"][ch])
    pred = None
    for y in range(out.shape[1]):
        for x in range(out.shape[2]):
            v = RQ.requant_s8(int(acc[ch, y, x]), mult, old + 1, relu=node.relu)
            if v != int(out[ch, y, x]):
                pred = (y, x, v, int(out[ch, y, x]))
                break
        if pred:
            break
    rec, _ = _first(model, case, data)
    ok = pred is not None and _matches(rec, "b2_pw", "out", ch, pred[0], pred[1], pred[2], pred[3])
    neg.control("03", ok, "ocr/case00 b2_pw shift[%d]=%d->%d (accumulators unchanged): %s" % (ch, old, old + 1, _desc(rec)))


def neg_add(ctx, neg):
    program, data, case = ctx["program"], ctx["data"], ctx["cases"][("coarse", "case00")]
    model = program.model("coarse").clone()
    node = model.node("s5_b2_add")
    m0 = int(node.p["add_mr"][0])
    m1 = m0 + (m0 >> 1)
    node.p["add_mr"][:] = m1
    ma, sa = int(node.p["add_ml"][0]), int(node.p["add_sl"][0])
    sb = int(node.p["add_sr"][0])
    a = data.node_out(case, node.inputs[0])
    b = data.node_out(case, node.inputs[1])
    out = data.node_out(case, node)
    pred = None
    for c in range(out.shape[0]):
        for y in range(out.shape[1]):
            for x in range(out.shape[2]):
                s = ST.rne_py(int(a[c, y, x]) * ma, sa) + ST.rne_py(int(b[c, y, x]) * m1, sb)
                v = ST.clamp(s, -128, 127)
                if v != int(out[c, y, x]):
                    pred = (c, y, x, v, int(out[c, y, x]))
                    break
            if pred:
                break
        if pred:
            break
    rec, _ = _first(model, case, data)
    ok = pred is not None and _matches(rec, "s5_b2_add", "out", *pred)
    neg.control("04", ok, "coarse/case00 s5_b2_add right leg M %d->%d: %s" % (m0, m1, _desc(rec)))


def neg_lif_thr(ctx, neg):
    program, data, case = ctx["program"], ctx["data"], ctx["cases"][("coarse", "case00")]
    model = program.model("coarse").clone()
    node = model.node("p4_lif")
    cur = data.node_out(case, node.inputs[0])                            # golden p4_current (S8)
    spk = data.node_out(case, node)
    thr = [int(v) for v in node.p["lif_thr"]]
    pred = None
    for c in range(spk.shape[0]):
        for y in range(spk.shape[1]):
            for x in range(spk.shape[2]):
                _, sp, _ = LF.lif_step_s16(0, int(cur[c, y, x]), thr[c] + 1, state_valid=False)
                if int(sp) != int(spk[c, y, x]):
                    pred = (c, y, x, int(sp), int(spk[c, y, x]))
                    break
            if pred:
                break
        if pred:
            break
    ch = pred[0]
    node.p["lif_thr"][ch] = thr[ch] + 1
    rec, _ = _first(model, case, data)
    ok = _matches(rec, "p4_lif", "out", *pred)
    neg.control("05", ok, "coarse/case00 p4_lif thr[%d]=%d->%d: %s" % (ch, thr[ch], thr[ch] + 1, _desc(rec)))


def neg_input(ctx, neg):
    program, data, case = ctx["program"], ctx["data"], ctx["cases"][("coarse", "case01")]
    model = program.model("coarse")
    node = model.node("stem")
    x = data.input(case).copy()
    ci, yi, xi = 1, 100, 200
    old = int(x[ci, yi, xi])
    new = _s8(old ^ 0x20)
    x[ci, yi, xi] = new
    delta = new - old
    w = node.p["weights"]                                                # [12,3,3,3]
    contrib = {}
    for ky in range(node.kh):
        for kx in range(node.kw):
            ty, tx = yi + node.pt - ky, xi + node.pl - kx
            if ty % node.sh == 0 and tx % node.sw == 0:
                oy, ox = ty // node.sh, tx // node.sw
                if 0 <= oy < node.out_shape[1] and 0 <= ox < node.out_shape[2]:
                    for o in range(node.cout):
                        contrib[(o, oy, ox)] = contrib.get((o, oy, ox), 0) + delta * int(w[o, ci, ky, kx])
    pos = sorted(k for k, v in contrib.items() if v != 0)[0]
    exp = int(data.node_acc(case, node)[pos])
    rec, _ = _first(model, case, data, x=x)
    neg.control("06", _matches(rec, "stem", "acc", pos[0], pos[1], pos[2], exp + contrib[pos], exp),
                "coarse/case01 input[%d,%d,%d]=%d->%d: %s" % (ci, yi, xi, old, new, _desc(rec)))


def neg_state(ctx, neg):
    program, data, case = ctx["program"], ctx["data"], ctx["cases"][("coarse", "warm_frame1")]
    model = program.model("coarse")
    node = model.node("p4_lif")
    st = data.state_in(case).copy()
    c, y, x = 2, 5, 7
    old = int(st[c, y, x])
    new = _s16(old ^ 0x4000)
    st[c, y, x] = new
    cur = int(data.node_out(case, node.inputs[0])[c, y, x])
    ns, sp, _ = LF.lif_step_s16(new, cur, int(node.p["lif_thr"][c]), state_valid=True)
    g_sp = int(data.node_out(case, node)[c, y, x])
    g_st = int(data.state_out_arr(case)[c, y, x])
    if int(sp) != g_sp:
        want = ("out", int(sp), g_sp)
    else:
        want = ("state", int(ns), g_st)
    rec, _ = _first(model, case, data, state_in=st, state_valid=True)
    ok = _matches(rec, "p4_lif", want[0], c, y, x, want[1], want[2])
    neg.control("07", ok, "coarse/warm_frame1 state_in[%d,%d,%d]=%d->%d: %s" % (c, y, x, old, new, _desc(rec)))


def neg_expected(ctx, neg):
    program, data, case = ctx["program"], ctx["data"], ctx["cases"][("helmet", "case01")]
    model = program.model("helmet")
    node = model.node("b5_pw")
    out = data.node_out(case, node).copy()
    old = int(out[40, 3, 2])
    out[40, 3, 2] = _s8(old ^ 1)
    rec, _ = _first(model, case, data, exp_tamper={("b5_pw", "out"): out})
    ok1 = _matches(rec, "b5_pw", "out", 40, 3, 2, old, int(out[40, 3, 2]))
    neg.control("08a", ok1, "helmet/case01 b5_pw EXPECTED out[40,3,2] %d->%d: %s" % (old, int(out[40, 3, 2]), _desc(rec)))
    acc = data.node_acc(case, node).copy()
    old = int(acc[5, 1, 1])
    acc[5, 1, 1] = old + 256
    rec, _ = _first(model, case, data, exp_tamper={("b5_pw", "acc"): acc})
    neg.control("08b", _matches(rec, "b5_pw", "acc", 5, 1, 1, old, old + 256),
                "helmet/case01 b5_pw EXPECTED acc[5,1,1] %d->%d: %s" % (old, old + 256, _desc(rec)))


def neg_golden_files(ctx, neg, tmp):
    g = ctx["g"]
    entry = g.entry("helmet", "case00", "node_output", "b3_dw")
    src = g.abspath(entry)
    root = os.path.join(tmp, "g_golden")
    dst = os.path.join(root, gio.manifest_relpath(entry.path))
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    with open(src, "rb") as f:
        raw = bytearray(f.read())
    results = {}
    for tag, mutate in (("flipped bit", lambda b: b.__setitem__(len(b) // 2, b[len(b) // 2] ^ 0x08)),
                        ("truncated", lambda b: b.__delitem__(slice(len(b) - 3, len(b)))),
                        ("unaltered", lambda b: None)):
        b = bytearray(raw)
        mutate(b)
        with open(dst, "wb") as f:
            f.write(bytes(b))
        gt = gio.Golden(root, manifest=g.pkg_manifest, verify_manifest=False)
        try:
            gt.read_bytes(entry)
            results[tag] = "accepted"
        except gio.GoldenError as e:
            results[tag] = "rejected: %s" % str(e).split(":")[-1].strip()[:70]
    os.remove(dst)
    gt = gio.Golden(root, manifest=g.pkg_manifest, verify_manifest=False)
    try:
        gt.read_bytes(entry)
        results["missing"] = "accepted"
    except gio.GoldenError as e:
        results["missing"] = "rejected: %s" % str(e)[:60].replace(root, "<tmp>")
    ok = (results["flipped bit"].startswith("rejected") and results["truncated"].startswith("rejected") and
          results["missing"].startswith("rejected") and results["unaltered"] == "accepted")
    neg.control("09", ok, "golden file of helmet/case00 b3_dw: flipped bit -> %s; truncated -> %s; missing -> %s; unaltered -> %s"
                % (results["flipped bit"], results["truncated"], results["missing"], results["unaltered"]))


def neg_package_files(neg, tmp):
    root = os.path.join(tmp, "pkg")
    src = prog.fpga_root()
    files = ["src/model/SHA256SUMS.txt", "weights/SHA256SUMS.txt", "src/model/layer_programs/layer_program_helmet.json"]
    files += ["src/model/contract/helmet/%s" % f for f in ("graph.json", "index.json", "meta.json", "params.bin")]
    files += ["weights/helmet.rows192.bin", "weights/helmet.params_g12.bin"]
    for rel in files:
        d = os.path.join(root, rel)
        os.makedirs(os.path.dirname(d), exist_ok=True)
        shutil.copyfile(os.path.join(src, rel), d)
    res = {}

    def attempt(tag, source="contract"):
        try:
            m = gr.load_model("helmet", root=root, source=source)
            res[tag] = "accepted (%d nodes)" % len(m.nodes)
        except prog.PackageError as e:
            res[tag] = "rejected: %s" % str(e).replace(root, "<tmp>")[:90]

    attempt("intact", "contract")
    attempt("intact packed", "packed")
    pb = os.path.join(root, "src/model/contract/helmet/params.bin")
    with open(pb, "rb") as f:
        raw = bytearray(f.read())
    raw[1234] ^= 0x01
    with open(pb, "wb") as f:
        f.write(bytes(raw))
    attempt("params.bin one bit flipped", "contract")
    raw[1234] ^= 0x01
    with open(pb, "wb") as f:
        f.write(bytes(raw))
    rb = os.path.join(root, "weights/helmet.rows192.bin")
    with open(rb, "rb") as f:
        raw = bytearray(f.read())
    raw[4321] ^= 0x80
    with open(rb, "wb") as f:
        f.write(bytes(raw))
    attempt("rows192.bin one bit flipped", "packed")
    raw[4321] ^= 0x80
    with open(rb, "wb") as f:
        f.write(bytes(raw))
    os.remove(os.path.join(root, "weights/helmet.params_g12.bin"))
    attempt("params_g12.bin missing", "packed")
    ok = (res["intact"].startswith("accepted") and res["intact packed"].startswith("accepted") and
          all(res[k].startswith("rejected") for k in ("params.bin one bit flipped", "rows192.bin one bit flipped",
                                                      "params_g12.bin missing")))
    neg.control("10", ok, "; ".join("%s -> %s" % (k, v) for k, v in sorted(res.items())))


def neg_tiles(ctx, neg):
    program, data, case = ctx["program"], ctx["data"], ctx["cases"][("helmet", "case00")]
    model = program.model("helmet")
    node = model.node("b4_pw")
    x = data.node_out(case, node.inputs[0])
    tiles = list(node.tiles)
    node._tiles = tiles[:-1]                                            # one tile missing
    try:
        out, acc, ncmd, cover = model.regen_node_tilewise(node, x)
        miss = int(np.count_nonzero(cover == 0))
        ok_a = miss > 0 and ncmd != len(tiles) * node.G
        wrong = not np.array_equal(out, data.node_out(case, node))
    finally:
        node._tiles = None
    neg.control("11a", ok_a and wrong, "helmet b4_pw tile grid without its last tile: %d elements never written, "
                "command count %d != %d, tensor differs from golden: %s" % (miss, ncmd, len(tiles) * node.G, wrong))
    node._tiles = tiles + [tiles[0]]                                    # one tile twice
    try:
        out, acc, ncmd, cover = model.regen_node_tilewise(node, x)
        dup = int(np.count_nonzero(cover == 2))
    finally:
        node._tiles = None
    neg.control("11b", dup > 0 and not np.all(cover == 1), "helmet b4_pw tile grid with a duplicated tile: %d elements written twice" % dup)


def _rne_halfup(prod, sh):
    prod = ops.to_i64(prod)
    sh = ops.to_i64(sh)
    one = np.int64(1)
    mag = np.abs(prod)
    q = mag >> sh
    rem = mag & ((one << sh) - one)
    half = (one << sh) >> one
    q = q + ((sh > 0) & (rem >= half))
    return np.where(prod < 0, -q, q)


def _rne_halfdown(prod, sh):
    prod = ops.to_i64(prod)
    sh = ops.to_i64(sh)
    one = np.int64(1)
    mag = np.abs(prod)
    q = mag >> sh
    rem = mag & ((one << sh) - one)
    half = (one << sh) >> one
    q = q + ((sh > 0) & (rem > half))
    return np.where(prod < 0, -q, q)


def neg_kernels(ctx, neg):
    program, data, cases = ctx["program"], ctx["data"], ctx["cases"]
    # --- RNE half-up: the golden itself catches it (one exact tie with an even quotient)
    orig = ops.rne_shift
    found = []
    try:
        ops.rne_shift = _rne_halfup
        for key in sorted(cases):
            rec, run = _first(program.model(key[0]), cases[key], data)
            if rec is not None:
                found.append((key, rec))
    finally:
        ops.rne_shift = orig
    # prediction: the first element, in execution order, where round-half-up differs from the golden
    pred = None
    for n in program.model("helmet").nodes:
        if n.is_conv and n.requant and pred is None:
            acc = data.node_acc(cases[("helmet", "case00")], n)
            out = data.node_out(cases[("helmet", "case00")], n)
            M = n.p["mult"].astype(np.int64)
            S = n.p["shift"].astype(np.int64)
            prod = acc.astype(np.int64) * M.reshape(-1, 1, 1)
            mag = np.abs(prod)
            rem = mag & ((np.int64(1) << S.reshape(-1, 1, 1)) - 1)
            half = (np.int64(1) << S.reshape(-1, 1, 1)) >> 1
            tie = (S.reshape(-1, 1, 1) > 0) & (rem == half) & (prod > 0)
            idx = np.argwhere(tie)
            for c, y, x in idx:
                v_up = min(127, (int(mag[c, y, x]) >> int(S[c])) + 1)
                if v_up != int(out[c, y, x]):
                    pred = (n.name, int(c), int(y), int(x), v_up, int(out[c, y, x]))
                    break
    ok = bool(found) and pred is not None and found[0][0] == ("helmet", "case00") and _matches(
        found[0][1], pred[0], "out", pred[1], pred[2], pred[3], pred[4], pred[5])
    neg.control("12a", ok, "RNE tie rule mutated to half-up: golden self-check fails in %d case(s); %s"
                % (len(found), _desc(found[0][1]) if found else "not detected"))
    # --- round half toward zero: informational (documents the coverage gap of the golden data)
    try:
        ops.rne_shift = _rne_halfdown
        gaps = []
        for key in sorted(cases):
            rec, run = _first(program.model(key[0]), cases[key], data)
            if rec is not None:
                gaps.append(key)
    finally:
        ops.rne_shift = orig
    neg.say("NEG-12b: note: RNE tie rule mutated to half-down (ties toward zero): golden self-check fails in %d case(s) "
            "(the only exact tie of the golden data has an even quotient: the golden cannot tell RNE from "
            "half-down; ties with an odd quotient are validated by the scalar reference in selftest)" % len(gaps))
    # --- scalar-reference unit tests must catch kernel mutants
    mutants = []

    def lif_leak2(cur, old, thr, valid, leak_shift=2):
        return orig_lif(cur, old, thr, valid, leak_shift)

    def conv_swapped(x, w, bias, stride, pad, depthwise=False):
        pt, pb, pl, pr = pad
        return orig_conv(x, w, bias, stride, (pl, pr, pt, pb), depthwise)

    def mean36_off(x):
        x = ops.to_i64(x)
        s = x.reshape(x.shape[0], -1).sum(axis=1)
        return (((s + 17) >> 2) * ops.MEAN36_SCALE >> ops.MEAN36_SHIFT).reshape(-1, 1, 1), {"neg_lanes": 0}

    orig_lif, orig_conv = ops.lif_step, ops.conv_acc
    for tag, patch, test in (
            ("requant RNE half-up", ("rne_shift", _rne_halfup), ST.t_requant),
            ("ADD tie rounding half-up", ("rne_shift", _rne_halfup), ST.t_add_mean_up),
            ("LIF leak shift 2", ("lif_step", lif_leak2), ST.t_lif),
            ("conv padding top/bottom <-> left/right", ("conv_acc", conv_swapped), ST.t_conv),
            ("MEAN36 rounding constant 17", ("mean36", mean36_off), ST.t_add_mean_up)):
        saved = getattr(ops, patch[0])
        c = ST.Counter(lambda s: None)
        setattr(ops, patch[0], patch[1])
        try:
            try:
                test(c)
                detected = c.errors > 0
            except Exception:                                        # a crash is a detection as well
                detected = True
                c.errors += 1
        finally:
            setattr(ops, patch[0], saved)
        mutants.append((tag, detected, c.errors))
    ok = all(d for _, d, _ in mutants)
    neg.control("12c", ok, "scalar-reference unit tests vs kernel mutants: " + "; ".join(
        "%s -> %s (%d)" % (t, "caught" if d else "MISSED", e) for t, d, e in mutants))
    # restore sanity: the unmutated kernels pass again
    c = ST.Counter(lambda s: None)
    ST.t_requant(c)
    ST.t_lif(c)
    ST.t_conv(c)
    neg.control("12d", c.errors == 0, "unmutated kernels pass the same tests again (checks=%d)" % c.checks)


def neg_xcheck(bundle, neg, tmp, root=None):
    """The bundle cross-check must fail on a corrupted copy of the generated bundle (13: one descriptor
    field, one ADD word, one weight-stage hash, a missing / altered / swapped command)."""
    import json
    import graph_ref_xcheck as X

    def variant(tag, edit_map=None, edit_lines=None, expect=None):
        d = os.path.join(tmp, "xc_" + tag)
        os.makedirs(os.path.join(d, "hex"), exist_ok=True)
        with open(os.path.join(bundle, "program.map.json")) as f:
            pm = json.load(f)
        with open(os.path.join(bundle, "hex", "cmds_index.hex")) as f:
            lines = f.read().split()
        if edit_map:
            edit_map(pm)
        if edit_lines:
            lines = edit_lines(lines)
        with open(os.path.join(d, "program.map.json"), "w") as f:
            json.dump(pm, f)
        with open(os.path.join(d, "hex", "cmds_index.hex"), "w") as f:
            f.write("\n".join(lines) + "\n")
        msgs = []
        rc, c = X.run_xcheck(d, root=root, say=msgs.append)
        hit = [m for m in msgs if m.startswith("  FAIL") and expect in m]
        return rc == 1 and c.errors >= 1 and bool(hit), (c.errors, hit[0].strip() if hit else "no matching failure: %r" % msgs[-3:])

    def swap(lines):
        lines = list(lines)
        lines[10], lines[11] = lines[11], lines[10]
        return lines

    def retile(lines):
        lines = list(lines)
        v = int(lines[5], 16) ^ (1 << 48)                              # tile_x of command 5 changed
        lines[5] = "%032x" % v
        return lines

    unaltered_ok, _ = (lambda r: (r[0] == 0, r))(X.run_xcheck(bundle, root=root, say=lambda s: None))
    cases = [
        ("a", "descriptor K of s2_pw", lambda pm: pm["nodes"][2].__setitem__("K", pm["nodes"][2]["K"] + 1), None, "K/G"),
        ("b", "ADD M_a of p4_temporal_fuse", lambda pm: pm["nodes"][11].__setitem__("add_m_a", pm["nodes"][11]["add_m_a"] + 1), None, "ADD legs"),
        ("c", "weight-stage rows192 hash", lambda pm: pm["sections"][2].__setitem__("sha256", "0" * 64), None, "weight-stage section 2"),
        ("d", "one command line missing", None, lambda ls: ls[:100] + ls[101:], "command count"),
        ("e", "tile_x of one command altered", None, retile, "generator command set"),
        ("f", "two commands swapped (set unchanged)", None, swap, "order"),
    ]
    results = []
    for tag, what, em, el, expect in cases:
        ok, info = variant(tag, em, el, expect)
        results.append((tag, what, ok, info))
    ok = unaltered_ok and all(r[2] for r in results)
    neg.control("13", ok, "bundle cross-check: unaltered bundle passes; " + "; ".join(
        "%s -> %s" % (what, "caught (%s)" % info[1][:60] if okk else "MISSED %s" % (info,)) for _, what, okk, info in results))


# --------------------------------------------------------------------------------- driver
def run_negative(say=print, root=None, golden=None, label="GRAPH_REF_NEG", bundle=None):
    """Returns (rc, Neg).  rc 0 PASS / 1 FAIL / 3 BLOCKED."""
    neg = Neg(say)
    try:
        g = gio.Golden(golden)
    except gio.GoldenBlocked as e:
        say("BLOCKED: %s" % e)
        say("%s: BLOCKED" % label)
        return 3, neg
    program = gr.load_program(root, "contract")
    data = G.Data(g)
    cases = dict(((c.model, c.case), c) for c in G.build_cases(g))
    ctx = {"program": program, "data": data, "cases": cases, "g": g}
    tmp = tempfile.mkdtemp(prefix="graph_ref_negative_")
    try:
        for fn in (neg_weight, neg_bias, neg_shift, neg_add, neg_lif_thr, neg_input, neg_state, neg_expected):
            fn(ctx, neg)
        neg_golden_files(ctx, neg, tmp)
        neg_package_files(neg, tmp)
        neg_tiles(ctx, neg)
        neg_kernels(ctx, neg)
        if bundle:
            neg_xcheck(bundle, neg, tmp, root)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    verdict = "PASS" if neg.errors == 0 and neg.controls > 0 else "FAIL"
    say("%s: %s controls=%d errors=%d" % (label, verdict, neg.controls, neg.errors))
    return (0 if verdict == "PASS" else 1), neg


if __name__ == "__main__":
    sys.exit(run_negative()[0])
