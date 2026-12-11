#!/usr/bin/env python3
"""graph_ref.py - graph-level integer oracle of the EyeInTheSky models (Verification plan VN-10).

Executes the 84 nodes of the four models (coarse A95 47, helmet 13, plate 12, OCR 12) with pure
integer arithmetic from the layer programs (src/model/layer_programs) and the weights of the
package (contract OIHW view src/model/contract/<model>/params.bin, or the packed view
weights/<model>.rows192/params_g12/lif_cfg2944), regenerates the tensor of every node, whole
or tile by tile, and slices any node by (tile, group) so the expected content of every
command is available.  The golden data of $EITS_GOLDEN is the judge (self-check mode below).
numpy is required (the CLI prints 'BLOCKED: numpy' and exits 3 when it is missing).

API for a testbench generator (python 3.9, numpy):

    import sys; sys.path.insert(0, ".../Verification/oracle")
    import graph_ref as gr

    prog = gr.load_program()                 # 84 nodes, every input SHA-256 checked (PackageError)
    m = prog.model("coarse")                 # or gr.load_model("helmet")   source="contract"|"packed"
    x = gr.synthetic_input(m, seed=1)        # S8 CHW; or gr.golden_input("coarse", "case00")
    r0 = m.run(x)                            # cold start (LIF state_valid = 0)
    r0.tensor("s2_pw"), r0.acc("s2_pw")      # int8 [C,H,W] and int32 accumulators (bias included)
    r0.tensor_bytes("s2_pw")                 # DDR image: CHW, 1 B per S8 sample, 4 B (LE) per head element
    r0.state_out                             # int16 [64,24,40] LIF state after the frame
    r1 = m.run(x2, state_in=r0.state_out)    # warm frame (state_valid = 1)
    for cmd in m.commands("s2_pw"):          # tile-outer, group-inner (Spec R-EX-04, P12-05);
        cmd.g, cmd.tile, cmd.lanes, cmd.mask #   order="group_outer" gives the cmds_*.hex order
        lanes = r0.command_lanes(cmd)        # int64 (pixels, 12): lanes of group g, raster in the tile
        words = r0.command_words(cmd)        # per pixel one 384 bit python int (lane l = v & 0xFFFFFFFF)
    m.locate("s2_pw", c=5, y=40, x=100)      # -> Location(tile index, tile, group, lane, pixel)
    m.run_node("s2_pw", [golden_s2_dw])      # one node from given input tensors (no cascade)
    m.command_compute("s2_pw", golden_s2_dw, g, tile)   # one command recomputed from its source patch
    m.regen_node_tilewise("s2_pw", golden_s2_dw)        # whole tensor rebuilt tile by tile
    m.node("s2_pw").reload_flags()           # per command: new source patch needed? (DW: always)
    m.regen_node_groupwise("p3_add", [a, b]) # non-conv node (ADD/UP2X/MEAN/LIF) rebuilt group by group
    r0.vectors("p4_lif")                     # 12-lane vector view of any tensor (LIF: 6 x 960 = 5760)
    recs = r0.head_records("vehicle_head")   # head record v2 (Spec D.8): (g, tile_y, tile_x, payload)
    gr.tl.reassemble_head((8, 48, 80), recs) # firmware rule -> (S32 tensor, problems)
    gr.write_case(r0, outdir, "case00")      # golden-like directory (golden_io readable)
    n = m.node("p3_add"); n.add_params()     # (M_a, SH_a, M_b, SH_b), n.add_param_words() = CR-P0-14 words
    n.rows192(), n.params_g12(), n.group_params(g)      # weight-stage bytes / lane parameters of a layer

Numeric contract (Spec B2.3): S8 in/out, S32 accumulator with bias (wrap + flag on overflow),
requant = RNE on the magnitude of acc*M >> SH (U24 M, shift 0..55, ReLU/clamp), ADD = two
independent RNE legs + S33 sum + ONE S8 clamp (legs a = inputs[0], b = inputs[1]), UP2X
nearest, MEAN36 (sum+18)>>2 then *1821>>14, MEAN2 (a+b+1)>>1, LIF update = old - (old>>3) +
current on S33, clamp S16, spike = v >= thr, soft reset (old = 0 when the state is not valid),
heads = raw S32 accumulators.

Command line (graph_ref_check.py implements it; exit status 0 PASS, 1 FAIL, 2 usage, 3 BLOCKED):
    graph_ref.py selftest                   kernel / packer / tile unit tests (no golden needed)
    graph_ref.py check                      every node of every golden case vs the golden files
                                            last line: 'GRAPH_REF: PASS nodes=N cases=M errors=0'
    graph_ref.py negative                   negative controls (one weight / parameter / input flipped)
    graph_ref.py xcheck-bundle DIR          tile/group/program view vs a generated bundle (hex/, map)
    graph_ref.py all [--bundle DIR]         selftest + [xcheck] + check + negative, final verdict line
    graph_ref.py locate MODEL NODE C Y X    command coordinates of an element (mismatch localisation)
    graph_ref.py commands MODEL [NODE]      list commands (tile, group) of a model / node
    graph_ref.py emit MODEL OUTDIR ...      write a synthetic golden-like case directory
"""
import collections
import os
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import graph_ref_ops as ops          # noqa: E402
import graph_ref_prog as prog        # noqa: E402
import graph_ref_tile as tl          # noqa: E402

if ops.np is None:                                      # pragma: no cover
    if __name__ == "__main__":
        print("BLOCKED: numpy")
        print("GRAPH_REF: BLOCKED")
        sys.exit(3)
    raise ops.OpsBlocked("BLOCKED: numpy")
np = ops.np

MODELS = prog.MODELS
START_NODE = prog.START_NODE
PackageError = prog.PackageError
Tile, Command, Location = tl.Tile, tl.Command, tl.Location
tile_grid, pack_words384, unpack_words384 = tl.tile_grid, tl.pack_words384, tl.unpack_words384

_NP_DTYPE = {"|i1": np.int8, "|u1": np.uint8, "<i2": np.int16, "<i4": np.int32}
_EXT = {"|i1": "s8", "|u1": "u8", "<i2": "s16", "<i4": "s32"}


def _typed(a64, dtype):
    """int64 kernel result -> manifest dtype, range checked (a kernel bug must not wrap)."""
    dt = _NP_DTYPE[dtype]
    info = np.iinfo(dt)
    a = np.asarray(a64)
    if a.size and (int(a.min()) < info.min or int(a.max()) > info.max):
        raise OverflowError("kernel result [%d, %d] does not fit %s" % (int(a.min()), int(a.max()), dtype))
    return a.astype(dt)


NodeOut = collections.namedtuple("NodeOut", "out acc state stats")


# ------------------------------------------------------------------------------------ result
class Result(object):
    """One model run: tensors by node name (plus 'input'), S32 accumulators of the conv-like
    nodes, LIF state in/out, per-node statistics.  Tensors are CHW numpy arrays (int8 S8, uint8
    spike, int32 heads)."""

    def __init__(self, model, tensors, accs, stats, state_in, state_out, state_valid):
        self.model = model
        self.tensors = tensors
        self.accs = accs
        self.stats = stats
        self.state_in = state_in
        self.state_out = state_out
        self.state_valid = state_valid

    def _name(self, ref):
        return "input" if ref == "input" else self.model.node(ref).name

    def tensor(self, ref):
        return self.tensors[self._name(ref)]

    def acc(self, ref):
        """S32 accumulator (bias included, before requant) of a conv-like node."""
        return self.accs[self._name(ref)]

    def heads(self):
        return dict((n.name, self.tensors[n.name]) for n in self.model.nodes if n.is_head)

    def tensor_bytes(self, ref):
        """DDR image of a node tensor (CR-P0-08: contiguous CHW, little endian): 1 B per S8 sample or spike
        (the golden .u8 convention), 4 B per S32 head element."""
        return np.ascontiguousarray(self.tensor(ref)).tobytes()

    def command_lanes(self, cmd, what="out"):
        """int64 (pixels, 12): expected lanes of one command; what = 'out' (node result: S8, or
        S32 for a head) or 'acc' (S32 accumulator before requant)."""
        name = cmd.node.name
        if what not in ("out", "acc"):
            raise ValueError("what must be 'out' or 'acc'")
        src = self.tensors[name] if what == "out" else self.accs.get(name)
        if src is None:
            raise ValueError("%s has no accumulator in this result (non-conv node or keep_acc=False)" % name)
        return tl.slice_lanes(src, cmd.g, cmd.tile)

    def command_words(self, cmd, what="out"):
        """Canonical out_write_record words (384 bit python ints, one per pixel)."""
        return tl.pack_words384(self.command_lanes(cmd, what))

    def command_payload(self, cmd):
        """Head record v2 payload bytes of a command of a HEAD node (Spec D.8)."""
        if not cmd.node.is_head:
            raise ValueError("%s is not a HEAD node" % cmd.node.name)
        return tl.head_payload(self.command_lanes(cmd, "out"), cmd.lanes)

    def head_records(self, ref, order="tile_outer"):
        """All head records of a HEAD node as (g, tile_y, tile_x, payload bytes), one per command
        (CR-P0-09); tl.reassemble_head() turns them back into the S32 tensor."""
        n = self.model.node(ref)
        return [(cmd.g, cmd.tile.ty, cmd.tile.tx, self.command_payload(cmd)) for cmd in n.commands(order)]

    def vectors(self, ref, order="group_outer"):
        """12-lane vector view of any node tensor (ADD/LIF/UP2X/MEAN included): int64 (nvec, 12)."""
        return tl.vector_view(self.tensor(ref), order)


# ------------------------------------------------------------------------------------ model
class Model(object):
    """One model graph with its parameters; executes whole runs, single nodes and single
    commands.  Build it with load_model()/load_program()."""

    def __init__(self, name, raw, nodes, source, meta=None, assets=None):
        self.name = name
        self.raw = raw
        self.nodes = nodes
        self.by_name = dict((n.name, n) for n in nodes)
        self.source = source
        self.meta = meta or {}
        self.assets = assets
        self.input_shape = tuple(raw["input"]["shape_chw"])
        self.start_node = START_NODE[name]
        st = raw.get("state")
        self.state = None
        if st:
            self.state = dict(st)
            self.state_shape = tuple(st["shape_chw"])
            self.state_node = self.by_name[st["node"]]
            self.state_node.leak_shift = int(st["leak_shift"])
        else:
            self.state_shape = None
            self.state_node = None

    def __repr__(self):
        return "Model(%s, %d nodes, source=%s)" % (self.name, len(self.nodes), self.source)

    # ---- structure
    def node(self, ref):
        """Node by name, local index (int) or Node."""
        if isinstance(ref, prog.Node):
            return ref
        if isinstance(ref, int):
            if not 0 <= ref < len(self.nodes):
                raise KeyError("%s has %d nodes, no index %d" % (self.name, len(self.nodes), ref))
            return self.nodes[ref]
        try:
            return self.by_name[ref]
        except KeyError:
            raise KeyError("%s has no node %r" % (self.name, ref))

    @property
    def heads(self):
        return [n.name for n in self.nodes if n.is_head]

    def clone(self):
        """Deep copy of the parameters (negative controls mutate a clone, never the loaded data)."""
        nodes = [n.clone() for n in self.nodes]
        m = Model(self.name, self.raw, nodes, self.source, self.meta, self.assets)
        return m

    def commands(self, ref, order="tile_outer"):
        """Commands (tile x group) of a conv-like node, tile-outer/group-inner by default."""
        return self.node(ref).commands(order)

    def all_commands(self, order="tile_outer"):
        for n in self.nodes:
            for c in n.commands(order):
                yield c

    def locate(self, ref, c, y, x):
        """Command coordinates (tile index, tile, group, lane, pixel in tile) of element (c,y,x)."""
        n = self.node(ref)
        if not n.is_conv:
            raise ValueError("%s is not a conv-like node: no tile grid" % n.name)
        return tl.locate(n.out_shape, n.tiles, n.kind, c, y, x)

    # ---- input handling
    def as_input(self, x):
        """S8 CHW int8 array from an array / flat array / bytes of the model input."""
        if isinstance(x, (bytes, bytearray, memoryview)):
            a = np.frombuffer(bytes(x), dtype=np.int8)
        else:
            a = np.asarray(x)
            if a.dtype != np.int8:
                if a.size and (int(a.min()) < -128 or int(a.max()) > 127):
                    raise ValueError("input is not S8")
                a = a.astype(np.int8)
        n = int(np.prod(self.input_shape))
        if a.size != n:
            raise ValueError("%s input has %d elements, need %d (%r)" % (self.name, a.size, n, self.input_shape))
        return a.reshape(self.input_shape).copy()

    def cold_state(self):
        """Zero LIF state (int16) of a stateful model, None otherwise."""
        return None if self.state_shape is None else np.zeros(self.state_shape, dtype=np.int16)

    # ---- single node
    def run_node(self, ref, inputs, state_in=None, state_valid=None):
        """Execute one node on the given input tensors (list in node.inputs order, or one
        tensor).  Isolated from the rest of the graph: used to localise a faulty node without
        cascade.  Returns NodeOut(out, acc, state, stats); acc None for non-conv nodes."""
        n = self.node(ref)
        if not isinstance(inputs, (list, tuple)):
            inputs = [inputs]
        if len(inputs) != len(n.inputs):
            raise ValueError("%s needs %d input tensors, got %d" % (n.name, len(n.inputs), len(inputs)))
        return self._exec(n, [ops.to_i64(t) for t in inputs], state_in, bool(state_valid))

    def _exec(self, n, ins, state_in, state_valid):
        k = n.kind
        stats = {}
        acc = state = None
        if n.is_conv:
            x = ins[0]
            if x.shape != n.in_shape:
                raise ValueError("%s: input %r, expected %r" % (n.name, x.shape, n.in_shape))
            acc64 = ops.conv_acc(x, n.p["weights"], n.p["bias"], (n.sh, n.sw),
                                 (n.pt, n.pb, n.pl, n.pr), n.depthwise)
            accw, st = ops.acc_stats(acc64)
            stats.update(st)
            if n.requant:
                out, rs = ops.requant_s8(accw, n.p["mult"], n.p["shift"], n.relu)
                stats.update(rs)
            else:
                out = accw
            acc = accw.astype(np.int32)
        elif k == "ADD":
            out, st = ops.add_requant_align(ins[0], ins[1], n.p["add_ml"], n.p["add_sl"],
                                            n.p["add_mr"], n.p["add_sr"])
            stats.update(st)
        elif k == "UP2X":
            out = ops.upsample2x(ins[0])
        elif k == "MEAN36":
            out, st = ops.mean36(ins[0])
            stats.update(st)
        elif k == "MEAN2":
            out, st = ops.mean2(ins[0])
            stats.update(st)
        elif k == "LIF":
            cur, errs = ops.scaled32(ins[0], n.p["lif_mc"], n.p["lif_sc"])
            stats["current_errors"] = errs
            out, new, st = ops.lif_step(cur, state_in, n.p["lif_thr"], state_valid,
                                        getattr(n, "leak_shift", ops.LEAK_SHIFT))
            stats.update(st)
            state = _typed(new, "<i2")
        else:                                                   # pragma: no cover
            raise ValueError("unknown node kind %r" % k)
        if out.shape != n.out_shape:
            raise ValueError("%s: result %r, program says %r" % (n.name, out.shape, n.out_shape))
        return NodeOut(_typed(out, n.out_dtype), acc, state, stats)

    # ---- whole run
    def run(self, x, state_in=None, state_valid=None, keep_acc=True):
        """Execute the whole graph on the S8 input x.  state_in (int16, state_shape) is the LIF
        state of the previous frame; state_valid defaults to (state_in is not None): a cold
        frame (no/invalid state) integrates from old = 0.  Returns a Result."""
        if self.state is None:
            if state_in is not None or state_valid:
                raise ValueError("%s has no LIF state" % self.name)
        else:
            if state_valid is None:
                state_valid = state_in is not None
            if state_valid and state_in is None:
                raise ValueError("state_valid without state_in")
            if state_in is not None:
                state_in = np.asarray(state_in, dtype=np.int16)
                if state_in.shape != self.state_shape:
                    raise ValueError("state_in %r, need %r" % (state_in.shape, self.state_shape))
        tensors = {"input": self.as_input(x)}
        accs, stats = {}, {}
        state_out = None
        for n in self.nodes:
            o = self._exec(n, [ops.to_i64(tensors[t]) for t in n.inputs], state_in, bool(state_valid))
            tensors[n.name] = o.out
            stats[n.name] = o.stats
            if o.acc is not None and keep_acc:
                accs[n.name] = o.acc
            if o.state is not None:
                state_out = o.state
        return Result(self, tensors, accs, stats, state_in, state_out, bool(state_valid))

    # ---- one command / tile-by-tile regeneration
    def command_compute(self, ref, x, g, tile):
        """Recompute ONE command (tile x group) of a conv-like node from the node's input tensor x
        through its source patch (zero-padded crop, Spec R-EX-05): returns (acc, out) int64
        (pixels, 12) with dead lanes 0.  Independent of the whole-tensor path of run()."""
        n = self.node(ref)
        if not n.is_conv:
            raise ValueError("%s is not a conv-like node" % n.name)
        lanes = tl.group_lanes(n.cout, g)
        if lanes == 0:
            raise ValueError("group %d out of range for %s (C=%d)" % (g, n.name, n.cout))
        c0 = tl.LANES * g
        x = np.asarray(x)
        row0, col0, hp, wp = tl.patch_geometry(tile, n.kh, n.kw, n.sh, n.sw, n.pt, n.pl)
        if n.depthwise:
            patch = tl.crop_patch(x[c0:c0 + lanes], row0, col0, hp, wp)
        else:
            patch = tl.crop_patch(x, row0, col0, hp, wp)
        w = n.p["weights"][c0:c0 + lanes]
        acc64 = ops.conv_acc(patch, w, n.p["bias"][c0:c0 + lanes], (n.sh, n.sw), (0, 0, 0, 0), n.depthwise)
        if acc64.shape[1:] != (tile.th, tile.tw):
            raise ValueError("%s: tile %dx%d produced %r" % (n.name, tile.th, tile.tw, acc64.shape))
        accw = ops.wrap_s32(acc64)
        if n.requant:
            out, _ = ops.requant_s8(accw, n.p["mult"][c0:c0 + lanes], n.p["shift"][c0:c0 + lanes], n.relu)
        else:
            out = accw
        pix = tile.th * tile.tw
        acc_l = np.zeros((pix, tl.LANES), dtype=np.int64)
        out_l = np.zeros((pix, tl.LANES), dtype=np.int64)
        acc_l[:, :lanes] = accw.reshape(lanes, pix).T
        out_l[:, :lanes] = np.asarray(out).reshape(lanes, pix).T
        return acc_l, out_l

    def source_patch(self, ref, x, g, tile):
        """The source patch a command reads (Spec R-EX-05 / pool layouts): int64 [channels, hp, wp]
        with zero padding outside the plane; DW commands read only the 12 channels of their group."""
        n = self.node(ref)
        row0, col0, hp, wp = tl.patch_geometry(tile, n.kh, n.kw, n.sh, n.sw, n.pt, n.pl)
        x = np.asarray(x)
        if n.depthwise:
            c0 = tl.LANES * g
            x = x[c0:c0 + tl.group_lanes(n.cout, g)]
        return tl.crop_patch(x, row0, col0, hp, wp).astype(np.int64)

    def regen_node_tilewise(self, ref, x, order="tile_outer"):
        """Rebuild the whole output tensor of a conv-like node command by command (every tile x
        group from its source patch).  Returns (out, acc, ncommands, cover) where cover is the
        per-element write count (must be all ones: tiles and groups partition the tensor)."""
        n = self.node(ref)
        out = np.zeros(n.out_shape, dtype=np.int64)
        acc = np.zeros(n.out_shape, dtype=np.int64)
        cover = np.zeros(n.out_shape, dtype=np.int16)
        ncmd = 0
        ones = np.ones((1,), dtype=np.int16)
        for cmd in n.commands(order):
            acc_l, out_l = self.command_compute(n, x, cmd.g, cmd.tile)
            tl.scatter_lanes(acc, cmd.g, cmd.tile, acc_l)
            tl.scatter_lanes(out, cmd.g, cmd.tile, out_l)
            c0, t = tl.LANES * cmd.g, cmd.tile
            cover[c0:c0 + cmd.lanes, t.ty:t.ty + t.th, t.tx:t.tx + t.tw] += ones
            ncmd += 1
        return _typed(out, n.out_dtype), acc.astype(np.int32), ncmd, cover


    def regen_node_groupwise(self, ref, inputs, state_in=None, state_valid=None):
        """Rebuild a NON-conv node (ADD, UP2X, MEAN36, MEAN2, LIF) one 12-lane group at a time:
        group g takes channels 12g..12g+11 of every input and of every per-channel parameter
        (M/SH, thresholds) - the lane/channel alignment of the engine.  Independent of the
        whole-tensor kernel call.  Returns NodeOut(out, None, state, stats)."""
        n = self.node(ref)
        if n.is_conv:
            raise ValueError("%s is a conv-like node: use regen_node_tilewise" % n.name)
        if not isinstance(inputs, (list, tuple)):
            inputs = [inputs]
        ins = [ops.to_i64(t) for t in inputs]
        out = np.zeros(n.out_shape, dtype=np.int64)
        new_state = np.zeros(n.out_shape, dtype=np.int64) if n.kind == "LIF" else None
        old = ops.to_i64(state_in) if (n.kind == "LIF" and state_in is not None) else None
        valid = bool(state_valid) if state_valid is not None else old is not None
        p = n.p
        for g in range(n.lane_groups):
            c0 = tl.LANES * g
            sl = slice(c0, c0 + tl.group_lanes(n.out_shape[0], g))
            if n.kind == "ADD":
                o, _ = ops.add_requant_align(ins[0][sl], ins[1][sl], p["add_ml"][sl], p["add_sl"][sl],
                                             p["add_mr"][sl], p["add_sr"][sl])
            elif n.kind == "UP2X":
                o = ops.upsample2x(ins[0][sl])
            elif n.kind == "MEAN36":
                o, _ = ops.mean36(ins[0][sl])
            elif n.kind == "MEAN2":
                o, _ = ops.mean2(ins[0][sl])
            else:                                                   # LIF
                cur, _ = ops.scaled32(ins[0][sl], p["lif_mc"][sl], p["lif_sc"][sl])
                o, ns, _ = ops.lif_step(cur, None if old is None else old[sl], p["lif_thr"][sl], valid,
                                        getattr(n, "leak_shift", ops.LEAK_SHIFT))
                new_state[sl] = ns
            out[sl] = o
        return NodeOut(_typed(out, n.out_dtype), None, None if new_state is None else _typed(new_state, "<i2"), {})


# ---------------------------------------------------------------------------------- program
class Program(object):
    """The four models with global node numbering (coarse 0-46, helmet 47-59, plate 60-71, OCR 72-83)."""

    def __init__(self, models, assets=None):
        self.models = models
        self.assets = assets
        self.nodes = []
        for name in MODELS:
            if name in models:
                self.nodes += models[name].nodes

    def model(self, name):
        return self.models[name]

    def node(self, ref):
        """Node by global id (int or digit string), 'model:name' or 'model:index'."""
        if isinstance(ref, int) or str(ref).isdigit():
            gid = int(ref)
            for n in self.nodes:
                if n.gid == gid:
                    return n
            raise KeyError("no node with global id %d" % gid)
        mname, _, local = str(ref).partition(":")
        if mname not in self.models or not local:
            raise KeyError("node reference %r is not an id, model:index or model:name" % (ref,))
        m = self.models[mname]
        return m.node(int(local) if local.isdigit() else local)

    def commands(self, order="tile_outer"):
        for m in self.models.values():
            for c in m.all_commands(order):
                yield c


def load_model(name, root=None, source="contract", verify=True, assets=None):
    """Load one model: layer program + parameters of the requested source view.  Every file that
    is read is checked against the SHA-256 lists of the package (PackageError on mismatch)."""
    if name not in MODELS:
        raise KeyError("unknown model %r (models: %s)" % (name, ", ".join(MODELS)))
    assets = assets or prog.Assets(root, verify)
    paths = prog.asset_paths(assets.root, name)
    raw = assets.json(paths["program"])
    nodes = prog.build_nodes(name, raw, assets, paths, source)
    meta = assets.json(paths["meta"])
    return Model(name, raw, nodes, source, meta, assets)


def load_program(root=None, source="contract", verify=True, models=MODELS):
    """Load all four models (84 nodes)."""
    assets = prog.Assets(root, verify)
    return Program(dict((m, load_model(m, source=source, assets=assets)) for m in models), assets)


# --------------------------------------------------------------------------- stimulus / io
def input_shape(model):
    """Input shape (C,H,W) of a model name from its (SHA-checked) layer program."""
    a = prog.Assets()
    return tuple(a.json(prog.asset_paths(a.root, model)["program"])["input"]["shape_chw"])


def synthetic_input(model, seed=1, kind="random"):
    """Deterministic S8 CHW stimulus for a model (name or Model).  kinds: random (uniform S8),
    extreme (random sign, magnitude 127/128), zero, max (127), min (-128), ramp (raster ramp),
    sparse (about 1/16 of the samples random, the rest 0)."""
    shape = model.input_shape if isinstance(model, Model) else input_shape(model)
    n = int(np.prod(shape))
    rs = np.random.RandomState(int(seed) & 0xFFFFFFFF)
    if kind == "random":
        a = rs.randint(-128, 128, size=n)
    elif kind == "extreme":
        a = np.where(rs.randint(0, 2, size=n) == 1, 127, -128)
    elif kind == "zero":
        a = np.zeros(n, dtype=np.int64)
    elif kind == "max":
        a = np.full(n, 127, dtype=np.int64)
    elif kind == "min":
        a = np.full(n, -128, dtype=np.int64)
    elif kind == "ramp":
        a = (np.arange(n) % 256) - 128
    elif kind == "sparse":
        a = np.where(rs.randint(0, 16, size=n) == 0, rs.randint(-128, 128, size=n), 0)
    else:
        raise ValueError("unknown stimulus kind %r" % kind)
    return a.astype(np.int8).reshape(shape)


def golden_input(model, case, golden=None):
    """SHA-checked golden input of a model/case as int8 CHW (needs $EITS_GOLDEN)."""
    g = golden or open_golden()
    ent = g.entry(model, "case01" if case == "warm_frame1" else case, "input")
    return np.frombuffer(g.read_bytes(ent), dtype=np.int8).reshape(ent.shape).copy()


def open_golden(root=None):
    """golden_io.Golden on $EITS_GOLDEN (golden_io.GoldenBlocked when the directory is absent)."""
    d = os.path.normpath(os.path.join(HERE, "..", "analysis"))
    if d not in sys.path:
        sys.path.insert(0, d)
    import golden_io as gio
    return gio.Golden(root)


def write_case(result, outdir, case="case00", model_name=None, state_in=None, say=None):
    """Write one run as a golden-like tree below outdir (readable with golden_io.Golden(
    outdir/golden, manifest=outdir/golden_manifest.json, verify_manifest=False)):
    <model>/<case>/input.s8, NNN_<node>.<s8|u8|s32>, acc/NNN_<node>.s32, state_in.s16, state_out.s16
    and the manifest golden_manifest.json (entries merged when it already exists).
    Returns the list of manifest entries written."""
    import hashlib
    import json
    m = result.model
    name = model_name or m.name
    root = os.path.join(outdir, "golden")
    base = os.path.join(root, name, case)
    files = []

    def put(rel, kind, node, index, dtype, arr):
        a = np.ascontiguousarray(arr)
        raw = a.astype(np.dtype(dtype)).tobytes()          # '|i1' '|u1' '<i2' '<i4': little endian
        path = os.path.join(base, rel)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(raw)
        files.append(dict(bytes=len(raw), case=case, dtype=dtype, index=index, kind=kind, model=name,
                          node=node, path="golden/%s/%s/%s" % (name, case, rel.replace(os.sep, "/")),
                          sha256=hashlib.sha256(raw).hexdigest(), shape_chw=list(a.shape)))

    put("input.s8", "input", None, -1, "|i1", result.tensors["input"])
    for n in m.nodes:
        put("%03d_%s.%s" % (n.idx, n.name, _EXT[n.out_dtype]), "node_output", n.name, n.idx,
            n.out_dtype, result.tensors[n.name])
        if n.name in result.accs:
            put("acc/%03d_%s.s32" % (n.idx, n.name), "accumulator", n.name, n.idx, "<i4", result.accs[n.name])
    if result.state_in is not None:
        put("state_in.s16", "state_in", None, -1, "<i2", result.state_in)
    if result.state_out is not None:
        put("state_out.s16", "state_out", None, -1, "<i2", result.state_out)
    man_path = os.path.join(outdir, "golden_manifest.json")
    man = {"files": [], "models": {}, "schema": "EITS_GRAPH_REF_SYNTHETIC_1"}
    if os.path.isfile(man_path):
        with open(man_path, "r") as f:
            man = json.load(f)
    keep = [e for e in man["files"] if not (e["model"] == name and e["case"] == case)]
    man["files"] = keep + files
    heads = dict((h, {"dtype": m.node(h).out_dtype, "node": h, "shape_chw": list(m.node(h).out_shape),
                      "bundle_golden_sha256": {}}) for h in m.heads)
    man["models"][name] = {"input": {"dtype": "|i1", "shape_chw": list(m.input_shape)}, "heads": heads}
    with open(man_path, "w") as f:
        json.dump(man, f, sort_keys=True)
    if say:
        say("wrote %d files below %s" % (len(files), base))
    return files


def package_root(root=None):
    return prog.fpga_root(root)


if __name__ == "__main__":
    import graph_ref_check                 # imports this file as module 'graph_ref'; this stub only dispatches
    sys.exit(graph_ref_check.main(sys.argv[1:]))
