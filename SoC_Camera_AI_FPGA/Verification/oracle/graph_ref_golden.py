#!/usr/bin/env python3
"""graph_ref_golden.py - self-check of the graph oracle (VN-10) against the external golden data.

Everything that is compared comes SHA-256 verified through golden_io (Verification/analysis):
every node output, every accumulator and the LIF states of EVERY golden case (coarse case00 /
case01 / warm_frame1, helmet, plate, OCR case00 / case01 = 9 cases, 215 node tensors, 175
accumulators, 4 states).  Per case four independent passes run:

  chained    the oracle executes the whole graph from the golden input (and golden state_in) and every
             node tensor (accumulator first, then output) and the LIF state are compared
  isolated   every node is executed alone on the GOLDEN tensors of its producers (no cascade)
  tile-wise  every conv-like node is rebuilt command by command (tile x group, from its source patch,
             tile-outer / group-inner) from the golden input tensor of the node; the tensor and the
             accumulators must equal the golden files and every element must be written exactly once
  group-wise every non-conv node (ADD, UP2X, MEAN, LIF) is rebuilt one 12-lane group at a time from the
             golden producer tensors; the head records (Spec D.8, one per command) are reassembled
             by the firmware rule and must equal the golden head tensors
  chain      the coarse warm chain: frame 0 -> own state_out -> frame 1 (state carried by the oracle)

and the packed view (rows192 / params_g12 / lif_cfg2944) executes all cases again.  Static package
checks (SHA-256 lists, topology, shapes, command counts, lane masks, packing identities) and a
comparison of the oracle's clamp / saturation statistics with the coverage section of the golden
manifest complete the self-check.

A mismatch is reported as  MISMATCH model= case= node=name(index) <what> c= y= x= got= exp=  plus the
command (tile, group, lane, pixel) that owns the element.  Exit status: 0 PASS, 1 FAIL, 3 BLOCKED.
Last line: 'GRAPH_REF: PASS nodes=N cases=M errors=0'.
"""
import collections
import hashlib
import os
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
_ANALYSIS = os.path.normpath(os.path.join(HERE, "..", "analysis"))
if _ANALYSIS not in sys.path:
    sys.path.insert(0, _ANALYSIS)
import graph_ref as gr                       # noqa: E402
import graph_ref_ops as ops                  # noqa: E402
import graph_ref_prog as prog                # noqa: E402
import graph_ref_tile as tl                  # noqa: E402
import golden_io as gio                      # noqa: E402

np = ops.np
EXPECTED_COMMANDS = {"coarse": 3182, "helmet": 145, "plate": 348, "ocr": 264}     # README_HANDOFF_VI section 8
EXPECTED_TOTAL_COMMANDS = 3939                                                    # Spec R-EX-04


# ------------------------------------------------------------------------------ golden cases
class Case(object):
    """One golden case: manifest entries of the input, the state in/out and the node files."""

    def __init__(self, g, model, case):
        self.model = model
        self.case = case
        in_case = "case01" if case == "warm_frame1" else case      # the warm frame reuses case01's input
        self.input = g.entry(model, in_case, "input")
        sin = g.entries(model, case, "state_in")
        sout = g.entries(model, case, "state_out")
        self.state_in = sin[0] if sin else None
        self.state_out = sout[0] if sout else None
        self.valid = self.state_in is not None

    def __repr__(self):
        return "%s/%s" % (self.model, self.case)


def build_cases(g):
    cases = []
    for model in gio.MODELS:
        if not g.entries(model=model):
            continue
        for case in g.cases(model):
            cases.append(Case(g, model, case))
    return cases


class Data(object):
    """SHA-verified golden bytes, cached; arrays are views of the cached bytes."""

    def __init__(self, g):
        self.g = g
        self._raw = {}

    def raw(self, entry):
        r = self._raw.get(entry.path)
        if r is None:
            r = self.g.read_bytes(entry)               # size + SHA-256 against the manifest
            self._raw[entry.path] = r
        return r

    def arr(self, entry):
        return np.frombuffer(self.raw(entry), dtype=np.dtype(entry.dtype)).reshape(entry.shape)

    def node_out(self, case, node):
        """Golden node tensor (node = name or Node)."""
        return self.arr(self.g.entry(case.model, case.case, "node_output", getattr(node, "name", node)))

    def node_acc(self, case, node):
        """Golden S32 accumulator of a conv-like node (node = name or Node)."""
        return self.arr(self.g.entry(case.model, case.case, "accumulator", getattr(node, "name", node)))

    def has_acc(self, case, node):
        try:
            self.g.entry(case.model, case.case, "accumulator", getattr(node, "name", node))
            return True
        except KeyError:
            return False

    def input(self, case):
        return self.arr(case.input)

    def state_in(self, case):
        return None if case.state_in is None else self.arr(case.state_in)

    def state_out_arr(self, case):
        return None if case.state_out is None else self.arr(case.state_out)


# --------------------------------------------------------------------------------- compare
class Run(object):
    """Counters + mismatch records of a self-check (shared by check and the negative controls)."""

    def __init__(self, say=print, quiet=False, list_limit=24):
        self.say = say
        self.quiet = quiet
        self.checks = 0
        self.errors = 0
        self.recs = []                 # mismatch records in comparison order
        self.counts = collections.Counter()
        self.list_limit = list_limit
        self.listed = 0
        self.n_nodes = 0
        self.n_cases = 0

    def ok(self, cond, what):
        self.checks += 1
        if not cond:
            self.errors += 1
            if not self.quiet and self.errors <= self.list_limit:
                self.say("  FAIL: %s" % what)
        return bool(cond)

    def first(self):
        return self.recs[0] if self.recs else None


def loc_text(model, node, c, y, x):
    """Command that owns element (c,y,x) of a node tensor: tile#/g/lane/pix, or the 12-lane vector."""
    try:
        if node is not None and node.is_conv:
            lo = tl.locate(node.out_shape, node.tiles, node.kind, c, y, x)
            t = lo.tile
            return "cmd tile#%d(ty=%d tx=%d th=%d tw=%d%s) g=%d lane=%d pix=%d" % (
                lo.ti, t.ty, t.tx, t.th, t.tw, " edge8" if t.edge8 else "", lo.g, lo.lane, lo.pixel)
        if node is not None:
            return "vec g=%d lane=%d pixel=%d" % (c // 12, c % 12, y * node.out_shape[2] + x)
    except (IndexError, ValueError):
        pass
    return "-"


def fmt_rec(r):
    node = r["node"]
    return "MISMATCH model=%s case=%s node=%s(%s) %s c=%d y=%d x=%d got=%d exp=%d nbad=%d [%s | %s]" % (
        r["model"], r["case"], node.name if node is not None else "-",
        node.gid if node is not None else "-", r["what"], r["c"], r["y"], r["x"], r["got"], r["exp"],
        r["nbad"], r["stage"], r["loc"])


def cmp_tensor(run, model, case, node, what, got, exp, stage):
    """One check: got (array) against the golden array exp.  A mismatch appends a record (first
    differing element in CHW raster order, number of differing elements) and prints it."""
    got = np.asarray(got)
    exp = np.asarray(exp)
    run.checks += 1
    run.counts[(stage, what)] += 1
    if got.shape == exp.shape and got.dtype == exp.dtype and np.array_equal(got, exp):
        return True
    run.errors += 1
    shape = tuple(exp.shape)
    if got.shape != exp.shape or got.dtype != exp.dtype:
        rec = dict(model=model, case=case, node=node, what=what, c=-1, y=-1, x=-1, got=-1, exp=-1,
                   nbad=-1, stage=stage, loc="shape/dtype %r %s != %r %s" % (got.shape, got.dtype, shape, exp.dtype))
    else:
        dt = exp.dtype
        gb = np.ascontiguousarray(got.astype(dt)).tobytes()
        eb = np.ascontiguousarray(exp).tobytes()
        mm = gio.first_mismatch(gb, eb, shape, dt.str)          # '|i1' '|u1' '<i2' '<i4' as in the manifest
        nbad = int(np.count_nonzero(got.astype(np.int64) != exp.astype(np.int64)))
        rec = dict(model=model, case=case, node=node, what=what, c=mm.c, y=mm.y, x=mm.x, got=mm.got,
                   exp=mm.exp, nbad=nbad, stage=stage, loc=loc_text(model, node, mm.c, mm.y, mm.x))
    run.recs.append(rec)
    if not run.quiet and run.listed < run.list_limit:
        run.say("  " + fmt_rec(rec))
        run.listed += 1
    return False


def model_entry(data, case, node):
    return data.g.entry(case.model, case.case, "node_output", node.name)


def chained(run, model, case, data, x=None, state_in=None, state_valid=None, exp_tamper=None, stage="chained"):
    """Whole-graph run from the golden input / state (or the given x / state) with every node
    compared (accumulator, then output) and the LIF state at the end.  Returns the Result.
    exp_tamper: optional dict (node name, what) -> replacement array of the expected data
    (negative controls: a corrupted expectation must be reported at exactly that element)."""
    xin = data.input(case) if x is None else x
    valid = case.valid if state_valid is None else bool(state_valid)
    if valid and state_in is None:
        state_in = data.state_in(case)
    res = model.run(xin, state_in=state_in if valid else None)
    tamper = exp_tamper or {}
    for n in model.nodes:
        if n.is_conv and data.has_acc(case, n.name) and not n.is_head:
            exp = tamper.get((n.name, "acc"), data.node_acc(case, n.name))
            cmp_tensor(run, case.model, case.case, n, "acc", res.acc(n), exp, stage)
        exp = tamper.get((n.name, "out"), data.node_out(case, n.name))
        cmp_tensor(run, case.model, case.case, n, "out", res.tensor(n), exp, stage)
        if not tamper:                                      # the DDR image of the tensor == the golden file bytes
            run.ok(res.tensor_bytes(n) == data.raw(model_entry(data, case, n)),
                   "%s/%s:%s tensor_bytes() == golden file bytes" % (case.model, case.case, n.name))
        if n.is_head:                                       # raw head: the golden accumulator is the output
            exp = tamper.get((n.name, "acc"), data.node_acc(case, n.name))
            cmp_tensor(run, case.model, case.case, n, "acc", res.acc(n), exp, stage)
    so = data.state_out_arr(case)
    if so is not None:
        exp = tamper.get(("state", "out"), so)
        cmp_tensor(run, case.model, case.case, model.state_node, "state", res.state_out, exp, stage)
    return res


def isolated(run, model, case, data, stage="isolated"):
    """Every node executed alone on the golden tensors of its producers; golden state for LIF."""
    for n in model.nodes:
        ins = [data.input(case) if t == "input" else data.node_out(case, t) for t in n.inputs]
        valid = case.valid
        o = model.run_node(n, ins, state_in=data.state_in(case) if valid else None, state_valid=valid)
        if n.is_conv and data.has_acc(case, n.name):
            cmp_tensor(run, case.model, case.case, n, "acc", o.acc, data.node_acc(case, n.name), stage)
        cmp_tensor(run, case.model, case.case, n, "out", o.out, data.node_out(case, n.name), stage)
        if o.state is not None and data.state_out_arr(case) is not None:
            cmp_tensor(run, case.model, case.case, n, "state", o.state, data.state_out_arr(case), stage)


def groupwise(run, model, case, data, stage="group-wise"):
    """Every non-conv node (ADD, UP2X, MEAN36, MEAN2, LIF) rebuilt one 12-lane group at a time from the
    golden producer tensors; returns the number of 12-lane vectors regenerated."""
    nvec = 0
    for n in model.nodes:
        if n.is_conv:
            continue
        ins = [data.input(case) if t == "input" else data.node_out(case, t) for t in n.inputs]
        valid = case.valid
        o = model.regen_node_groupwise(n, ins, state_in=data.state_in(case) if valid else None, state_valid=valid)
        cmp_tensor(run, case.model, case.case, n, "out", o.out, data.node_out(case, n.name), stage)
        if o.state is not None and data.state_out_arr(case) is not None:
            cmp_tensor(run, case.model, case.case, n, "state", o.state, data.state_out_arr(case), stage)
        nvec += tl.vector_view(o.out).shape[0]
    return nvec


def heads_reassembled(run, model, case, data, res, stage="head-records"):
    """Head record v2 (Spec D.8): the records of every HEAD node (one per tile x group command,
    payload = pixels x lanes S32 little endian) reassembled by the firmware rule equal the golden head."""
    nrec = 0
    for n in model.nodes:
        if not n.is_head:
            continue
        recs = res.head_records(n)
        nrec += len(recs)
        out, problems = tl.reassemble_head(n.out_shape, recs)
        run.ok(not problems, "%s/%s:%s head records: %s" % (case.model, case.case, n.name, problems[:2]))
        cmp_tensor(run, case.model, case.case, n, "out", out, data.node_out(case, n.name), stage)
    return nrec


def tilewise(run, model, case, data, stage="tile-wise"):
    """Every conv-like node rebuilt command by command from the golden input tensor of the node.
    Returns the number of commands executed."""
    ncmd_total = 0
    for n in model.nodes:
        if not n.is_conv:
            continue
        x = data.input(case) if n.inputs[0] == "input" else data.node_out(case, n.inputs[0])
        out, acc, ncmd, cover = model.regen_node_tilewise(n, x)
        ncmd_total += ncmd
        run.ok(ncmd == n.ncommands and ncmd == len(n.tiles) * n.G,
               "%s/%s:%s command count %d != tiles x groups %d" % (case.model, case.case, n.name, ncmd, n.ncommands))
        run.ok(bool(np.all(cover == 1)), "%s/%s:%s: every element written exactly once" % (case.model, case.case, n.name))
        cmp_tensor(run, case.model, case.case, n, "out", out, data.node_out(case, n.name), stage)
        if data.has_acc(case, n.name):
            cmp_tensor(run, case.model, case.case, n, "acc", acc, data.node_acc(case, n.name), stage)
    return ncmd_total


# ------------------------------------------------------------------------------- static part
def check_static(program, chk, say):
    """Structure of the 84-node program and the package identities (no golden needed)."""
    assets = program.assets
    total_cmds = 0
    per_model = {}
    for mname in gr.MODELS:
        m = program.model(mname)
        raw = m.raw
        nodes = m.nodes
        paths = prog.asset_paths(assets.root, mname)
        meta = m.meta
        graph = assets.json(paths["graph"])
        index = assets.json(paths["index"])
        chk.ok(len(nodes) == prog.NODE_COUNTS[mname], "%s has %d nodes (want %d)" % (mname, len(nodes), prog.NODE_COUNTS[mname]))
        chk.ok([n.idx for n in nodes] == list(range(len(nodes))), "%s node indices are 0..n-1" % mname)
        chk.ok(len(set(n.name for n in nodes)) == len(nodes), "%s node names are unique" % mname)
        chk.ok(raw["graph_sha256"] == meta["graph_sha256"] == prog.sha256_bytes(assets.read(paths["graph"])),
               "%s graph_sha256: layer program == contract meta == SHA-256 of contract graph.json" % mname)
        chk.ok(raw["source"]["params_bin"]["sha256"] == index["blob_sha256"] == prog.sha256_bytes(assets.read(paths["params"])),
               "%s params.bin SHA-256 == layer program source == contract index" % mname)
        glayers = graph["layers"]
        chk.ok(len(glayers) == len(nodes) and all(
            gl["name"] == n.name and gl["op"] == n.op and gl["inputs"] == n.inputs and
            tuple(gl["output_shape_chw"]) == n.out_shape for gl, n in zip(glayers, nodes)),
            "%s contract graph.json matches the layer program (names, ops, inputs, shapes)" % mname)
        chk.ok(tuple(raw["input"]["shape_chw"]) == tuple(graph["input"]["shape_chw"]) == m.input_shape,
               "%s input shape" % mname)
        outs = [o["id"] for o in raw["outputs"]]
        chk.ok(outs == m.heads, "%s heads %r == program outputs %r" % (mname, m.heads, outs))
        mcmds = 0
        by_name = dict((n.name, n) for n in nodes)
        for n in nodes:
            tag = "%s:%s" % (mname, n.name)
            fe = n.raw.get("executes_on", {}).get("full_engine", {})
            fe_kind = {"UPSAMPLE": "UP2X"}.get(fe.get("kind"), fe.get("kind"))
            chk.ok(fe_kind == n.kind, "%s kind %s == executes_on.full_engine.kind %s" % (tag, n.kind, fe.get("kind")))
            # producers and shapes
            chk.ok(n.dep[0] is None if n.inputs[0] == "input" else (n.dep[0] is not None and n.dep[0] < n.idx),
                   "%s first input resolves to the model input or an earlier node" % tag)
            for t, d in zip(n.inputs, n.dep):
                chk.ok(t == "input" or (d is not None and d < n.idx and by_name[t].out_shape == n.in_shape),
                       "%s producer %s has the input shape %r" % (tag, t, n.in_shape))
            chk.ok(n.inputs[0] != "input" or n.in_shape == m.input_shape, "%s model input shape" % tag)
            # output shape / dtype from the operation
            c0, h0, w0 = n.in_shape
            if n.is_conv:
                want = (n.cout, (h0 + n.pt + n.pb - n.kh) // n.sh + 1, (w0 + n.pl + n.pr - n.kw) // n.sw + 1)
                chk.ok(n.groups == (n.cout if n.depthwise else 1) and (not n.depthwise or c0 == n.cout), "%s groups" % tag)
                chk.ok(n.cin_g == (1 if n.depthwise else c0) and n.terms == n.cin_g * n.kh * n.kw, "%s terms %d" % (tag, n.terms))
                chk.ok(n.p["weights"].shape == (n.cout, n.cin_g, n.kh, n.kw) and n.p["bias"].shape == (n.cout,),
                       "%s weight / bias shapes" % tag)
                chk.ok(n.K == (n.terms + 15) // 16 and n.G == tl.group_count(n.cout), "%s K/G" % tag)
                chk.ok(n.relu == (n.raw["activation"] == "relu") and (n.requant or n.is_head), "%s relu / requant flags" % tag)
                chk.ok(n.requant == ("mult" in n.p) and (not n.requant or (n.p["mult"].shape == (n.cout,) and
                                                                            n.p["shift"].shape == (n.cout,))), "%s M/SH vectors" % tag)
                chk.ok(n.out_dtype == ("<i4" if n.is_head else "|i1"), "%s output dtype %s" % (tag, n.out_dtype))
                plan = fe.get("command_plan") or {}
                pk = n.raw["packing"]
                chk.ok(plan.get("G") == n.G and plan.get("K") == n.K and pk["rows192"]["G"] == n.G and
                       pk["rows192"]["K"] == n.K and pk["params_g12"]["groups"] == n.G and pk["rows192"]["rows"] == n.G * n.K,
                       "%s G/K agree with command plan and packing" % tag)
                chk.ok(plan.get("tiles") == len(n.tiles), "%s tile count %d == command plan %s" % (tag, len(n.tiles), plan.get("tiles")))
                chk.ok(plan.get("commands") == n.ncommands, "%s commands %d == plan %s" % (tag, n.ncommands, plan.get("commands")))
                chk.ok(plan.get("format") == n.fmt, "%s output format %s" % (tag, plan.get("format")))
                fl = plan.get("flags", {})
                chk.ok(fl.get("dw_sh2") == (n.depthwise and n.sh == 2) and fl.get("dw_sw2") == (n.depthwise and n.sw == 2) and
                       fl.get("stem_gray") == (n.kind == "STEM" and n.in_shape[0] == 1) and
                       fl.get("dense_packed_s1") == (n.kind == "DENSE_S1") and
                       fl.get("ocr_edge8") == any(t.edge8 for t in n.tiles), "%s command flags" % tag)
                mcmds += n.ncommands
            elif n.kind == "ADD":
                want = n.in_shape
                chk.ok(n.in_shape == by_name[n.inputs[1]].out_shape == by_name[n.inputs[0]].out_shape, "%s both ADD legs have the node shape" % tag)
                chk.ok(n.out_dtype == "|i1" and all(v.shape == (n.cout,) for v in n.p.values()), "%s ADD parameter shapes" % tag)
                try:
                    ma, sa, mb, sb = n.add_params()
                    chk.ok(0 < ma < (1 << 24) and 0 < mb < (1 << 24) and 0 <= sa < 64 and 0 <= sb < 64,
                           "%s ADD legs (M, SH) = (%d,%d) / (%d,%d) in range (CR-P0-14)" % (tag, ma, sa, mb, sb))
                except prog.PackageError as e:
                    chk.ok(False, str(e))
                legs = n.raw["quant"]["legs"]
                by_in = dict((leg["input"], leg) for leg in legs.values())
                chk.ok(set(by_in) == set(n.inputs) and n.raw["quant"]["clamp"] == [-128, 127] and
                       n.raw["quant"]["relu"] is False, "%s ADD legs cover both inputs, clamp S8, no ReLU" % tag)
            elif n.kind == "UP2X":
                want = (c0, 2 * h0, 2 * w0)
                chk.ok(n.out_dtype == "|i1", "%s output dtype" % tag)
            elif n.kind == "MEAN36":
                want = (c0, 1, 1)
                chk.ok((h0, w0) == (6, 6) and n.out_dtype == "|i1", "%s MEAN36 needs 6x6" % tag)
            elif n.kind == "MEAN2":
                want = (c0, 1, w0)
                chk.ok(h0 == 2 and n.out_dtype == "|i1", "%s MEAN2 needs 2 rows" % tag)
            elif n.kind == "LIF":
                want = n.in_shape
                q = n.raw["quant"]
                chk.ok(n.out_dtype == "|u1" and q["leak_shift"] == ops.LEAK_SHIFT and q["reset"] == "v-thr" and
                       q["spike"] == "v>=thr" and q["state_in"] == q["state_out"] == raw["state"]["id"],
                       "%s LIF semantics: leak shift 3, reset v-thr, spike v>=thr, one state" % tag)
                chk.ok(tuple(raw["state"]["shape_chw"]) == n.out_shape and raw["state"]["clip"] == "S16" and
                       raw["state"]["dtype"] == "<i2", "%s LIF state shape / S16" % tag)
                chk.ok(int(n.p["lif_thr"].min()) >= 1 and int(n.p["lif_thr"].max()) <= 32767, "%s LIF thresholds 1..32767" % tag)
                chk.ok(bool((n.p["lif_mc"] == 1).all() and (n.p["lif_sc"] == 0).all()) == bool(q["identity_current"]),
                       "%s identity current flag (M=1, SH=0)" % tag)
            else:                                                       # pragma: no cover
                want = None
            chk.ok(want == n.out_shape, "%s output shape %r == derived %r" % (tag, n.out_shape, want))
            # lane masks of the contract meta
            groups = tl.group_count(n.out_shape[0])
            chk.ok(meta["lane_masks"][n.name] == [tl.lane_mask(n.out_shape[0], g) for g in range(groups)],
                   "%s contract lane masks == prefix masks of 12-lane groups" % tag)
            # CR-P0-06 prerequisite: layer program shapes, bytes
            chk.ok(n.raw["output_bytes"] == (int(np.prod(n.out_shape)) * n.raw["output_bits"] + 7) // 8,
                   "%s output bytes = ceil(elements*bits/8)" % tag)
        total_cmds += mcmds
        per_model[mname] = mcmds
        chk.ok(mcmds == EXPECTED_COMMANDS[mname], "%s commands %d == %d" % (mname, mcmds, EXPECTED_COMMANDS[mname]))
        chk.ok(raw["summary"]["full_engine"]["commands"] == mcmds, "%s summary.full_engine.commands" % mname)
        if mname == "coarse":
            chk.ok(raw["summary"]["full_engine"]["lif_vectors_per_frame"] == 6 * 960 ==
                   tl.vector_view(np.zeros((64, 24, 40), dtype=np.int64)).shape[0], "coarse LIF vectors per frame 5760")
    chk.ok(total_cmds == EXPECTED_TOTAL_COMMANDS, "84-node program has %d commands (Spec R-EX-04: 3939)" % total_cmds)
    say("static: %d nodes, commands per model %s, total %d" % (len(program.nodes), dict(per_model), total_cmds))


# Spec v2.4 Bang tab:perf-est (per model: conv commands, ideal cycles = sum H*W*G*K, LEGACY32 weight load
# cycles, source patch loads, patch bytes read from DDR, "byte ghi tensor/head") and App. D.8 head record sizes
SPEC_PERF = {
    "coarse": dict(commands=3182, ideal=828960, wload=48864, loads=1919, pbytes=5748067, wbytes=4112640),
    "plate": dict(commands=348, ideal=86016, wload=7152, loads=188, pbytes=487529, wbytes=384768),
    "ocr": dict(commands=264, ideal=47120, wload=33264, loads=112, pbytes=147748, wbytes=142240),
    "helmet": dict(commands=145, ideal=23766, wload=8640, loads=77, pbytes=146174, wbytes=115203),
}
# D.8: coarse vehicle 30 x 4096 B; rider 120 x 6144 B + 120 x 512 B; helmet 1 x 12 B; plate 2 x 5120 + 2 x 2560 B;
# OCR 6 x 768 B + 3 x 384 B; one coarse pass occupies 930240 B of the 1 MiB output ring
SPEC_HEADS = {"vehicle_head": {4096: 30}, "rider_head": {6144: 120, 512: 120}, "logits": {12: 1},
              "corners": {5120: 2, 2560: 2}, "ctc_head": {768: 6, 384: 3}}
SPEC_RING_COARSE = 930240


def patch_stats(node):
    """(patch loads, bytes read from DDR) of a conv-like node under the CR-P0-08 model: one patch per tile
    (DW: per tile x group), the zero halo outside the plane is written by the loader, not read."""
    cin, h, w = node.in_shape
    loads = nbytes = 0
    for t in node.tiles:
        r0, c0, hp, wp = tl.patch_geometry(t, node.kh, node.kw, node.sh, node.sw, node.pt, node.pl)
        rr = max(0, min(r0 + hp, h) - max(r0, 0))
        cc = max(0, min(c0 + wp, w) - max(c0, 0))
        for chs in ([tl.group_lanes(node.cout, g) for g in range(node.G)] if node.depthwise else [cin]):
            loads += 1
            nbytes += chs * rr * cc
    return loads, nbytes


def check_spec_numbers(program, chk, say):
    """The oracle's tile grid, groups and patches reproduce the numbers the Spec derives for the same
    contract (perf-est table, head record sizes, ring occupancy)."""
    for mname in gr.MODELS:
        m = program.model(mname)
        sp = SPEC_PERF[mname]
        conv = [n for n in m.nodes if n.is_conv]
        loads = pbytes = 0
        for n in conv:
            a, b = patch_stats(n)
            loads += a
            pbytes += b
        ideal = sum(n.out_shape[1] * n.out_shape[2] * n.G * n.K for n in conv)
        wload = 48 * sum(n.G * n.K for n in conv)
        s8_bytes = sum(int(np.prod(n.out_shape)) for n in conv if not n.is_head)
        head_elems = sum(int(np.prod(n.out_shape)) for n in conv if n.is_head)
        head_bytes = 4 * head_elems
        got = dict(commands=sum(n.ncommands for n in conv), ideal=ideal, wload=wload, loads=loads, pbytes=pbytes)
        for k in ("commands", "ideal", "wload", "loads", "pbytes"):
            chk.ok(got[k] == sp[k], "%s Spec perf-est %s: oracle %d == Spec %d" % (mname, k, got[k], sp[k]))
        # the Spec's 'byte ghi tensor/head' counts every head element as ONE byte (heads are S32)
        chk.ok(s8_bytes + head_elems == sp["wbytes"],
               "%s Spec 'byte ghi tensor/head' %d == S8 tensor bytes %d + head ELEMENTS %d" % (mname, sp["wbytes"], s8_bytes, head_elems))
        say("  %-7s Spec write bytes %d count heads at 1 B/element; with S32 heads (4 B) the conv nodes write %d B" % (
            mname, sp["wbytes"], s8_bytes + head_bytes))
        for n in conv:
            if not n.is_head:
                continue
            sizes = collections.Counter(c.lanes * c.tile.th * c.tile.tw * 4 for c in n.commands("tile_outer"))
            chk.ok(dict(sizes) == SPEC_HEADS[n.name], "%s head records %s == Spec D.8 %s" % (n.name, dict(sizes), SPEC_HEADS[n.name]))
    # ring occupancy of one coarse pass: per record the 32 B head + the payload padded to a multiple of 32 B
    ring = 0
    for n in program.model("coarse").nodes:
        if n.is_head:
            ring += sum(32 + (c.lanes * c.tile.th * c.tile.tw * 4 + 31) // 32 * 32 for c in n.commands("tile_outer"))
    chk.ok(ring == SPEC_RING_COARSE, "coarse pass occupies %d B of the output ring == Spec D.8 %d" % (ring, SPEC_RING_COARSE))
    say("spec numbers: commands, ideal cycles, weight-load cycles, patch loads / bytes and head record sizes of the 4 models "
        "reproduce the Spec perf-est table and D.8; coarse ring occupancy %d B" % ring)


def check_packing(program, packed, chk, say):
    """contract view == packed view; forward packing of the contract tensors == shipped bytes."""
    assets = program.assets
    for mname in gr.MODELS:
        a, b = program.model(mname), packed.model(mname)
        diffs = prog.compare_params(a.nodes, b.nodes)
        chk.ok(not diffs, "%s contract params == packed (rows192/params_g12/lif_cfg/legs) view: %r" % (mname, diffs[:3]))
        paths = prog.asset_paths(assets.root, mname)
        rows = assets.read(paths["rows"])
        g12 = assets.read(paths["g12"])
        seg_end = 0
        for n in a.nodes:
            if not n.is_conv:
                continue
            r, pg = n.raw["packing"]["rows192"], n.raw["packing"]["params_g12"]
            chk.ok(n.rows192() == rows[r["offset_bytes"]:r["offset_bytes"] + r["nbytes"]],
                   "%s:%s pack_rows192(OIHW weights) == shipped rows192.bin segment" % (mname, n.name))
            chk.ok(n.params_g12() == g12[pg["offset_bytes"]:pg["offset_bytes"] + pg["nbytes"]],
                   "%s:%s pack_params_g12 == shipped params_g12.bin segment" % (mname, n.name))
            chk.ok(r["offset_bytes"] == seg_end, "%s:%s rows192 segments are contiguous" % (mname, n.name))
            seg_end = r["offset_bytes"] + r["nbytes"]
        chk.ok(seg_end == len(rows), "%s rows192.bin is fully covered by the layer segments" % mname)
        for n in a.nodes:
            if n.kind == "LIF":
                blob = prog.pack_lif_cfg2944(n.p["lif_mc"], n.p["lif_sc"], n.p["lif_thr"])
                chk.ok(blob == assets.read(paths["lif"]), "%s:%s pack_lif_cfg2944 == shipped lif_cfg2944.bin" % (mname, n.name))
    say("packing: contract view == packed view; forward packing reproduces every shipped segment")


# --------------------------------------------------------------------- coverage statistics
def check_stats(program, cases, g, data, run, say):
    """Clamp / saturation / accumulator-width statistics of the oracle on the two cold cases of
    each model must reproduce the coverage section of golden_manifest.json."""
    man = g.manifest["models"]
    total_ties = collections.Counter()
    for mname in gr.MODELS:
        m = program.model(mname)
        conv, add = collections.Counter(), collections.Counter()
        bits = 0
        sat = 0
        for case in cases:
            if case.model != mname or case.case not in ("case00", "case01"):
                continue
            res = m.run(data.input(case))
            for n in m.nodes:
                st = res.stats[n.name]
                if n.is_conv and n.requant and st["clamp_hi"] + st["clamp_lo"]:
                    conv[n.name] += st["clamp_hi"] + st["clamp_lo"]
                if n.kind == "ADD" and st["add_sat"]:
                    add[n.name] += st["add_sat"]
                if n.is_conv:
                    bits = max(bits, st["acc_bits"])
                    run.ok(st["s32_overflow"] == 0, "%s:%s S32 overflow flag stays 0" % (mname, n.name))
                    total_ties[mname] += st.get("ties", 0)
                if n.kind == "LIF":
                    sat += st["lif_sat"]
        cov = man[mname]["coverage"]
        run.ok(dict(conv) == cov["s8_conv_clamp_events"]["per_node"] and sum(conv.values()) == cov["s8_conv_clamp_events"]["total"],
               "%s S8 conv clamp events %s == manifest %s" % (mname, dict(conv), cov["s8_conv_clamp_events"]["per_node"]))
        run.ok(dict(add) == cov["s8_add_saturation_events"]["per_node"] and
               sum(add.values()) == cov["s8_add_saturation_events"]["total"],
               "%s ADD saturation events %s == manifest %s" % (mname, dict(add), cov["s8_add_saturation_events"]["per_node"]))
        run.ok(bits == cov["acc_bits_observed_max"], "%s max accumulator width %d bit == manifest %d" % (mname, bits, cov["acc_bits_observed_max"]))
        run.ok(sat == cov.get("state_saturated_cells", 0), "%s LIF saturated cells %d == manifest %s" % (mname, sat, cov.get("state_saturated_cells")))
        say("stats %-7s conv clamp events %3d (%d nodes), ADD saturations %3d (%d nodes), acc %d bit, "
            "exact RNE ties %d" % (mname, sum(conv.values()), len(conv), sum(add.values()), len(add), bits, total_ties[mname]))
    return total_ties


def check_heads(program, cases, g, data, res_by_case, run):
    """SHA-256 of the head tensors of the cold cases == bundle_golden_sha256 of the manifest."""
    for case in cases:
        if case.case not in ("case00", "case01"):
            continue
        m = program.model(case.model)
        for h, (dtype, shape) in sorted(g.heads(case.model).items()):
            want = g.manifest["models"][case.model]["heads"][h]["bundle_golden_sha256"][case.case]
            got = hashlib.sha256(res_by_case[(case.model, case.case)].tensor(h).astype("<i4").tobytes()).hexdigest()
            run.ok(got == want and dtype == "<i4" and tuple(m.node(h).out_shape) == shape,
                   "%s/%s head %s SHA-256 == manifest bundle_golden_sha256" % (case.model, case.case, h))


def check_slicing_vs_golden_io(program, cases, g, data, run, say, per_node=5):
    """slice_lanes() equals golden_io.Tensor.tile() (the golden reader's own slicing) on a spread of
    commands of every conv-like node of every model (case00)."""
    n_sample = 0
    for case in cases:
        if case.case != "case00":
            continue
        m = program.model(case.model)
        for n in m.nodes:
            if not n.is_conv:
                continue
            gt = g.node_output(case.model, case.case, n.name)
            cmds = list(n.commands("tile_outer"))
            step = max(1, len(cmds) // per_node)
            for cmd in cmds[::step][:per_node] + [cmds[-1]]:
                mine = tl.slice_lanes(data.node_out(case, n.name), cmd.g, cmd.tile)
                t = cmd.tile
                theirs = gt.tile(12 * cmd.g, 12, t.ty, t.tx, t.th, t.tw)
                run.ok(mine.tolist() == theirs, "%s/%s:%s slice_lanes == golden_io tile() for tile#%d g=%d"
                       % (case.model, case.case, n.name, cmd.ti, cmd.g))
                n_sample += 1
    say("slicing: %d commands compared with golden_io.Tensor.tile()" % n_sample)


# ------------------------------------------------------------------------------- entry points
def run_check(say=print, root=None, golden=None, final=True, label="GRAPH_REF"):
    """The self-check.  Returns (rc, run) with rc 0 PASS / 1 FAIL / 3 BLOCKED; prints the verdict line."""
    run = Run(say)
    cases = []
    try:
        g = gio.Golden(golden)
    except gio.GoldenBlocked as e:
        say("BLOCKED: %s" % e)
        say("%s: BLOCKED" % label)
        return 3, run
    except gio.GoldenError as e:
        say("GOLDEN FAIL: %s" % e)
        say("%s: FAIL nodes=0 cases=0 errors=1" % label)
        run.errors += 1
        return 1, run
    try:
        program = gr.load_program(root, "contract")
        packed = gr.load_program(root, "packed")
    except prog.PackageError as e:
        say("PACKAGE FAIL: %s" % e)
        say("%s: FAIL nodes=0 cases=0 errors=1" % label)
        run.errors += 1
        return 1, run
    say("package root : %s" % program.assets.root)
    say("golden dir   : %s (manifest SHA-256 %s)" % (g.root, g.manifest_sha256))
    try:
        data = Data(g)
        cases = build_cases(g)
        say("cases       : %s" % ", ".join(repr(c) for c in cases))
        frames = dict((f["case"], f) for f in g.warm_frames("coarse"))
        for c in cases:
            if c.model == "coarse" and c.case in frames:
                run.ok(c.valid == frames[c.case]["state_valid"], "%r state_valid %s matches chain.json" % (c, c.valid))

        # ---- static package checks
        st = prog.Check(say)
        check_static(program, st, say)
        check_spec_numbers(program, st, say)
        check_packing(program, packed, st, say)
        for mname in gr.MODELS:
            st.ok(g.manifest["models"][mname]["graph_sha256"] == program.model(mname).raw["graph_sha256"],
                  "%s graph_sha256 of the golden manifest == layer program" % mname)
        run.checks += st.checks
        run.errors += st.errors
        say("static checks: %d checks, %d errors" % (st.checks, st.errors))

        # ---- per case passes
        res_by_case = {}
        n_nodes = n_acc = 0
        n_cmds = n_vec = n_rec = 0
        for case in cases:
            m = program.model(case.model)
            before = (run.checks, run.errors)
            res = chained(run, m, case, data)
            res_by_case[(case.model, case.case)] = res
            isolated(run, m, case, data)
            ncmd = tilewise(run, m, case, data)
            n_cmds += ncmd
            n_vec += groupwise(run, m, case, data)
            n_rec += heads_reassembled(run, m, case, data, res)
            n_nodes += len(m.nodes)
            n_acc += sum(1 for n in m.nodes if n.is_conv)
            say("%-16s nodes=%2d acc=%2d commands=%4d checks=%4d errors=%d  spikes=%s" % (
                repr(case), len(m.nodes), sum(1 for n in m.nodes if n.is_conv), ncmd, run.checks - before[0],
                run.errors - before[1],
                int(res.tensor("p4_lif").sum()) if case.model == "coarse" else "-"))

        # ---- warm chain with the state carried by the oracle itself
        cm = program.model("coarse")
        c1 = next(c for c in cases if c.model == "coarse" and c.case == "warm_frame1")
        r0 = res_by_case[("coarse", "case00")]
        before = (run.checks, run.errors)
        chained(run, cm, c1, data, x=data.input(c1), state_in=r0.state_out, state_valid=True, stage="chain")
        run.ok(np.array_equal(r0.state_out, data.state_in(c1)), "oracle state_out of frame 0 == golden state_in of frame 1")
        run.counts[("chain", "state_in")] += 1
        say("warm chain      frame0 (case00, cold) -> oracle state -> frame1 (case01 input): checks=%d errors=%d"
            % (run.checks - before[0], run.errors - before[1]))

        # ---- the packed view executes every case as well
        before = (run.checks, run.errors)
        for case in cases:
            chained(run, packed.model(case.model), case, data, stage="packed")
        say("packed view     %d cases executed from rows192/params_g12/lif_cfg2944: checks=%d errors=%d"
            % (len(cases), run.checks - before[0], run.errors - before[1]))

        # ---- heads vs bundle SHA, statistics vs manifest coverage, slicing vs golden_io
        before = (run.checks, run.errors)
        check_heads(program, cases, g, data, res_by_case, run)
        ties = check_stats(program, cases, g, data, run, say)
        check_slicing_vs_golden_io(program, cases, g, data, run, say)
        say("heads / statistics / slicing: checks=%d errors=%d" % (run.checks - before[0], run.errors - before[1]))

        # ---- golden coverage
        out_n = sum(v for (stg, what), v in run.counts.items() if stg == "chained" and what == "out")
        acc_n = sum(v for (stg, what), v in run.counts.items() if stg == "chained" and what == "acc")
        st_n = sum(v for (stg, what), v in run.counts.items() if stg == "chained" and what == "state") + \
            run.counts[("chain", "state_in")]
        man_out = len(g.entries(kind="node_output"))
        man_acc = len(g.entries(kind="accumulator"))
        man_st = len(g.entries(kind="state_out")) + len(g.entries(kind="state_in"))
        run.ok((man_out, man_acc, man_st) == (215, 175, 4),
               "manifest lists 215 node tensors, 175 accumulators, 4 states (Verification Plan VI-09), got %d/%d/%d"
               % (man_out, man_acc, man_st))
        run.ok(out_n == man_out and acc_n == man_acc and st_n == man_st,
               "golden coverage: node tensors %d/%d, accumulators %d/%d, states %d/%d" % (out_n, man_out, acc_n, man_acc, st_n, man_st))
        say("golden coverage: node_output %d/%d, accumulator %d/%d, state %d/%d; %d commands regenerated tile by tile, "
            "%d 12-lane vectors of the non-conv nodes regenerated group by group, %d head records reassembled"
            % (out_n, man_out, acc_n, man_acc, st_n, man_st, n_cmds, n_vec, n_rec))
        say("RNE exact ties seen in the golden data: %d (ties are validated against the scalar reference in selftest)"
            % sum(ties.values()))
    except (gio.GoldenError, prog.PackageError) as e:
        run.errors += 1
        say("FAIL: %s" % e)

    nodes = sum(v for (stg, what), v in run.counts.items() if stg == "chained" and what == "out")
    if cases and nodes:
        say("nodes=%d counts the node tensors compared in the chained pass: %s over %d cases (84 distinct nodes)" % (
            nodes, " + ".join("%s/%s %d" % (c.model, c.case, len(program.model(c.model).nodes)) for c in cases), len(cases)))
    say("self-check totals: %d checks, %d errors" % (run.checks, run.errors))
    f = run.first()
    if f is not None:
        say("FIRST MISMATCH: " + fmt_rec(f))
        seen = collections.OrderedDict()
        for r in run.recs:
            key = (r["stage"], r["model"], r["case"], r["node"].name if r["node"] is not None else "-", r["what"])
            if key not in seen:
                seen[key] = r
        say("per-node mismatch locations (first element of each failing tensor, %d tensors):" % len(seen))
        for i, (key, r) in enumerate(seen.items()):
            if i >= 60:
                say("  ... %d more" % (len(seen) - 60))
                break
            say("  %-9s %s/%s node=%s %s first (c=%d y=%d x=%d) got=%d exp=%d, %d elements differ" % (
                key[0], key[1], key[2], key[3], key[4], r["c"], r["y"], r["x"], r["got"], r["exp"], r["nbad"]))
    ncase = len(cases)
    verdict = "PASS" if run.errors == 0 and run.checks > 0 and nodes > 0 else "FAIL"
    run.n_nodes, run.n_cases = nodes, ncase
    say("%s: %s nodes=%d cases=%d errors=%d" % (label, verdict, nodes, ncase, run.errors))
    return (0 if verdict == "PASS" else 1), run


if __name__ == "__main__":
    sys.exit(run_check()[0])
