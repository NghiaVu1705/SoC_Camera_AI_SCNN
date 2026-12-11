#!/usr/bin/env python3
"""graph_ref_check.py - command line of the graph oracle (graph_ref.py dispatches here).

    graph_ref.py selftest                       kernel / packer / tile unit tests (no golden needed)
    graph_ref.py check [--golden DIR]           every node of every golden case vs the golden files
                                                last line 'GRAPH_REF: PASS nodes=N cases=M errors=0'
    graph_ref.py negative [--golden DIR] [--bundle DIR]
                                                negative controls (corrupt one thing, expect the report)
    graph_ref.py xcheck-bundle DIR              oracle vs generated bundle (program.map.json, hex/cmds_index.hex)
    graph_ref.py all [--bundle DIR] [--golden DIR]
                                                selftest + [xcheck] + check + negative; the last line is
                                                'GRAPH_REF: PASS nodes=N cases=M errors=0' (errors = all steps)
    graph_ref.py locate MODEL NODE C Y X [--case CASE] [--golden DIR]
                                                command (tile, group, lane, pixel) owning an element, its
                                                source patch, lane parameters, and with --case the golden value
    graph_ref.py commands MODEL [NODE] [--order tile_outer|group_outer] [--limit N]
                                                list nodes / commands (tile x group)
    graph_ref.py emit MODEL OUTDIR [--seed N] [--kind K] [--frames N]
                                                synthetic stimulus run(s) written as a golden-like tree
                                                (OUTDIR/golden + OUTDIR/golden_manifest.json, golden_io readable)
Environment: EITS_GOLDEN (golden directory), EITS_FPGA_ROOT (package root, default: this file's package).
Exit status: 0 PASS, 1 FAIL, 2 usage, 3 BLOCKED (numpy or the golden directory missing).
"""
import os
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
try:
    import graph_ref as gr
except ImportError:                                         # numpy missing (graph_ref_ops.OpsBlocked)
    print("BLOCKED: numpy")
    print("GRAPH_REF: BLOCKED")
    sys.exit(3)
import graph_ref_golden as G                 # noqa: E402
import graph_ref_negative as N               # noqa: E402
import graph_ref_ops as ops                  # noqa: E402
import graph_ref_prog as prog                # noqa: E402
import graph_ref_selftest as ST              # noqa: E402
import graph_ref_tile as tl                  # noqa: E402
import graph_ref_xcheck as X                 # noqa: E402

np = ops.np
gio = G.gio


def _opt(args, name, default=None, cast=str):
    """Pop '--name value' from args."""
    if name in args:
        i = args.index(name)
        if i + 1 >= len(args):
            raise SystemExit("usage: option %s needs a value" % name)
        v = cast(args[i + 1])
        del args[i:i + 2]
        return v
    return default


def cmd_selftest(args):
    return 0 if ST.run_selftest().errors == 0 else 1


def cmd_check(args):
    golden = _opt(args, "--golden")
    rc, run = G.run_check(golden=golden)
    return rc


def cmd_negative(args):
    golden = _opt(args, "--golden")
    bundle = _opt(args, "--bundle")
    return N.run_negative(golden=golden, bundle=bundle)[0]


def cmd_xcheck(args):
    if len(args) != 1:
        print("usage: graph_ref.py xcheck-bundle DIR")
        return 2
    return X.run_xcheck(args[0])[0]


class _Failed(object):
    """Stand-in result of a step that crashed: one error, rc 1."""
    errors = 1
    n_nodes = 0
    n_cases = 0


def _step(title, fn):
    """Run one step of `all`; an exception is reported with its traceback and counted as one error."""
    print("== %s ==" % title)
    try:
        return fn()
    except (prog.PackageError, gio.GoldenError) as e:
        if isinstance(e, gio.GoldenBlocked):
            print("BLOCKED: %s" % e)
            return 3, _Failed
        print("FAIL: %s" % e)
        return 1, _Failed
    except (Exception, SystemExit):                         # a crashing step (also a generator's SystemExit)
        import traceback                                    # must not hide the verdict line
        traceback.print_exc(file=sys.stdout)
        print("FAIL: step '%s' crashed" % title)
        return 1, _Failed


def cmd_all(args):
    golden = _opt(args, "--golden")
    bundle = _opt(args, "--bundle")
    errors = 0
    rcs = []
    run = _Failed

    def selftest():
        st = ST.run_selftest()
        return (0 if st.errors == 0 else 1), st

    rc, st = _step("selftest", selftest)
    errors += st.errors
    rcs.append(rc)
    if bundle:
        rc, xc = _step("xcheck-bundle %s" % bundle, lambda: X.run_xcheck(bundle, label="GRAPH_REF_XCHECK"))
        errors += xc.errors
        rcs.append(rc)
    rc, run = _step("check (golden self-check)", lambda: G.run_check(golden=golden, label="GRAPH_REF_CHECK"))
    errors += run.errors
    rcs.append(rc)
    rcn, neg = _step("negative controls", lambda: N.run_negative(golden=golden, bundle=bundle))
    errors += neg.errors
    rcs.append(rcn)
    if 1 in rcs or errors:
        verdict, rc = "FAIL", 1
    elif 3 in rcs:
        verdict, rc = "BLOCKED", 3
    else:
        verdict, rc = "PASS", 0
    if verdict == "BLOCKED":
        print("GRAPH_REF: BLOCKED")
    else:
        print("GRAPH_REF: %s nodes=%d cases=%d errors=%d" % (verdict, run.n_nodes, run.n_cases, errors))
    return rc


def _resolve(program, model, node):
    m = program.model(model)
    return m, m.node(int(node) if str(node).isdigit() else node)


def cmd_locate(args):
    golden = _opt(args, "--golden")
    case = _opt(args, "--case")
    if len(args) != 5:
        print("usage: graph_ref.py locate MODEL NODE C Y X [--case CASE]")
        return 2
    model, node, c, y, x = args[0], args[1], int(args[2]), int(args[3]), int(args[4])
    program = gr.load_program(models=(model,)) if model in gr.MODELS else None
    if program is None:
        print("unknown model %r" % model)
        return 2
    m, n = _resolve(program, model, node)
    print("node %s:%s (global id %d) kind=%s %s -> %s" % (model, n.name, n.gid, n.kind, n.in_shape, n.out_shape))
    if not n.is_conv:
        g, lane, pix = c // 12, c % 12, y * n.out_shape[2] + x
        print("not a conv-like node: 12-lane vector g=%d lane=%d pixel=%d (group_outer index %d, pixel_outer index %d)"
              % (g, lane, pix, g * n.out_shape[1] * n.out_shape[2] + pix, pix * n.lane_groups + g))
    else:
        lo = m.locate(n, c, y, x)
        t = lo.tile
        cmds = list(n.commands("tile_outer"))
        seq_t = next(cm.seq for cm in cmds if cm.ti == lo.ti and cm.g == lo.g)
        seq_g = next(cm.seq for cm in n.commands("group_outer") if cm.ti == lo.ti and cm.g == lo.g)
        print("element (c=%d, y=%d, x=%d): command tile#%d (ty=%d tx=%d th=%d tw=%d edge8=%d) group g=%d (lanes %d, mask 0x%03X)"
              % (c, y, x, lo.ti, t.ty, t.tx, t.th, t.tw, t.edge8, lo.g, tl.group_lanes(n.cout, lo.g), tl.lane_mask(n.cout, lo.g)))
        print("  lane %d, pixel %d of the tile (py=%d, px=%d); command #%d of %d tile-outer, #%d group-outer"
              % (lo.lane, lo.pixel, lo.py, lo.px, seq_t, len(cmds), seq_g))
        r0, c0, hp, wp = tl.patch_geometry(t, n.kh, n.kw, n.sh, n.sw, n.pt, n.pl)
        print("  source patch: origin (row %d, col %d), %d x %d, %s" % (
            r0, c0, hp, wp, "12 channels %d..%d" % (12 * lo.g, 12 * lo.g + tl.group_lanes(n.cout, lo.g) - 1)
            if n.depthwise else "all %d input channels" % n.in_shape[0]))
        bias, mult, sh = n.group_params(lo.g)
        print("  lane parameters (params_g12 group %d): bias=%d M=%d SH=%d relu=%d fmt=%d; weight rows %d..%d"
              % (lo.g, bias[lo.lane], mult[lo.lane], sh[lo.lane], n.relu, n.fmt, lo.g * n.K, (lo.g + 1) * n.K - 1))
    if case:
        try:
            g = gr.open_golden(golden)
        except gio.GoldenBlocked as e:
            print("BLOCKED: %s" % e)
            return 3
        data = G.Data(g)
        cs = dict(((cc.model, cc.case), cc) for cc in G.build_cases(g))
        if (model, case) not in cs:
            print("no golden case %s/%s" % (model, case))
            return 2
        cobj = cs[(model, case)]
        res = m.run(data.input(cobj), state_in=data.state_in(cobj) if cobj.valid else None)
        got, exp = int(res.tensor(n)[c, y, x]), int(data.node_out(cobj, n)[c, y, x])
        line = "golden %s/%s: out oracle=%d golden=%d %s" % (model, case, got, exp, "MATCH" if got == exp else "MISMATCH")
        if n.is_conv:
            ga, ge = int(res.acc(n)[c, y, x]), int(data.node_acc(cobj, n)[c, y, x])
            line += "; acc oracle=%d golden=%d %s" % (ga, ge, "MATCH" if ga == ge else "MISMATCH")
        print(line)
    return 0


def cmd_commands(args):
    order = _opt(args, "--order", "tile_outer")
    limit = _opt(args, "--limit", 20, int)
    if not args or args[0] not in gr.MODELS:
        print("usage: graph_ref.py commands MODEL [NODE] [--order tile_outer|group_outer] [--limit N]")
        return 2
    program = gr.load_program(models=(args[0],))
    m = program.model(args[0])
    if len(args) == 1:
        tot = 0
        for n in m.nodes:
            tot += n.ncommands
            print("%3d %-18s %-8s %-14s -> %-14s G=%2d K=%2d tiles=%3d commands=%4d" % (
                n.gid, n.name, n.kind, n.in_shape, n.out_shape, n.G, n.K, len(n.tiles), n.ncommands))
        print("%s: %d commands" % (args[0], tot))
        return 0
    n = m.node(int(args[1]) if args[1].isdigit() else args[1])
    cmds = list(n.commands(order))
    print("%s:%s %s: %d tiles x %d groups = %d commands, order %s" % (args[0], n.name, n.kind, len(n.tiles), n.G, len(cmds), order))
    for cm in cmds[:limit]:
        t = cm.tile
        print("  #%-4d tile#%-3d (ty=%d tx=%d th=%d tw=%d%s) g=%d lanes=%d mask=0x%03X" % (
            cm.seq, cm.ti, t.ty, t.tx, t.th, t.tw, " edge8" if t.edge8 else "", cm.g, cm.lanes, cm.mask))
    if len(cmds) > limit:
        print("  ... %d more" % (len(cmds) - limit))
    return 0


def cmd_emit(args):
    seed = _opt(args, "--seed", 1, int)
    kind = _opt(args, "--kind", "random")
    frames = _opt(args, "--frames", 1, int)
    if len(args) != 2 or args[0] not in gr.MODELS:
        print("usage: graph_ref.py emit MODEL OUTDIR [--seed N] [--kind K] [--frames N]")
        return 2
    model = gr.load_model(args[0])
    out = os.path.realpath(args[1])
    pkg = os.path.realpath(prog.fpga_root())
    if out == pkg or out.startswith(pkg + os.sep):
        print("refusing to write inside the package: %s" % out)
        return 2
    if frames > 1 and model.state is None:
        print("%s has no LIF state: --frames needs coarse" % args[0])
        return 2
    state = None
    for i in range(frames):
        x = gr.synthetic_input(model, seed + i, kind)
        res = model.run(x, state_in=state)
        gr.write_case(res, out, "case%02d" % i, say=print)
        state = res.state_out
    print("emit: %d frame(s) of %s (seed %d, kind %s) below %s" % (frames, args[0], seed, kind, out))
    return 0


COMMANDS = {"selftest": cmd_selftest, "check": cmd_check, "negative": cmd_negative, "xcheck-bundle": cmd_xcheck,
            "all": cmd_all, "locate": cmd_locate, "commands": cmd_commands, "emit": cmd_emit}


def main(argv):
    if not argv or argv[0] in ("-h", "--help", "help") or argv[0] not in COMMANDS:
        print(__doc__)
        return 2 if argv and argv[0] not in ("-h", "--help", "help") else 0
    try:
        return COMMANDS[argv[0]](list(argv[1:]))
    except gio.GoldenBlocked as e:
        print("BLOCKED: %s" % e)
        print("GRAPH_REF: BLOCKED")
        return 3
    except (prog.PackageError, gio.GoldenError) as e:
        print("FAIL: %s" % e)
        print("GRAPH_REF: FAIL nodes=0 cases=0 errors=1")
        return 1
    except Exception:                                       # an internal error is a FAIL with a verdict line
        import traceback
        traceback.print_exc(file=sys.stdout)
        print("GRAPH_REF: FAIL nodes=0 cases=0 errors=1 (internal error)")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
