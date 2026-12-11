#!/usr/bin/env python3
"""generate_io_frame.py - padframe + 45-degree chamfered seal ring around a
finished core GDS.

Design agnostic: the core GDS and the pad names come from the tier's report
directory (Report-OpenROAD/<tier>/), not from a hardcoded ALU pin list.

  python3 scripts/generate_io_frame.py --report-dir Report-OpenROAD/tier1_csr \
          --design tier1_csr --top eits_p10_csr --max-pads 64

The frame is only built when the design has <= --max-pads ports: a pad ring is
meaningless for a multi-thousand-pin block, so larger tiers skip it (exit 0)
instead of producing a fictional layout.

Layers written (ASAP7 numbering used by this flow):
  M1..M7 rings for the seal ring, M5/M6 pad bodies, (97/0) passivation opening,
  (235/0) chip boundary, (60/2) text labels.
The ORFS core GDS is never modified; the frame is written next to it as
<design>_chip_with_io_frame.gds.
"""
import argparse
import json
import re
import sys
from pathlib import Path

import klayout.db as pya


def um_to_dbu(um, dbu):
    return int(round(um / dbu))


def make_chamfered_box(x1, y1, x2, y2, chamfer):
    c = chamfer
    return pya.Polygon([
        pya.Point(x1 + c, y1), pya.Point(x2 - c, y1),
        pya.Point(x2, y1 + c), pya.Point(x2, y2 - c),
        pya.Point(x2 - c, y2), pya.Point(x1 + c, y2),
        pya.Point(x1, y2 - c), pya.Point(x1, y1 + c),
    ])


def make_chamfered_ring(x1, y1, x2, y2, width, chamfer):
    outer = make_chamfered_box(x1, y1, x2, y2, chamfer)
    inner = make_chamfered_box(x1 + width, y1 + width, x2 - width, y2 - width,
                               max(0, chamfer - width))
    return pya.Region(outer) - pya.Region(inner)


def read_ports(report_dir, design, top):
    """Pad names: DEF PINS of the finished block, else netlist header, else IO<n>."""
    metrics = report_dir / "metrics.json"
    if metrics.is_file():
        try:
            m = json.load(open(metrics))
        except Exception:
            m = {}
        for art in m.get("artefacts", []):
            if art.get("file", "").endswith("6_final.def"):
                p = Path(art["path"])
                if p.is_file():
                    names = []
                    in_pins = False
                    for line in p.read_text(errors="replace").splitlines():
                        if line.startswith("PINS"):
                            in_pins = True
                            continue
                        if in_pins and line.startswith("END PINS"):
                            break
                        if in_pins:
                            mm = re.match(r"^\s*-\s+(\S+)\s+\+\s+NET\s+(\S+)", line)
                            if mm:
                                names.append(mm.group(1))
                    if names:
                        return names, "DEF PINS (%s)" % p.name
        n_io = (m.get("cells") or {}).get("io_ports")
        if n_io:
            return ["IO%d" % i for i in range(int(n_io))], "metrics.json design__io"
    v = report_dir / (design + ".v")
    if v.is_file():
        txt = v.read_text(errors="replace")
        mm = re.search(r"module\s+%s\s*\((.*?)\);" % re.escape(top), txt, re.S)
        if mm:
            names = [x for x in re.findall(r"[A-Za-z_][\w$]*", mm.group(1))
                     if x not in ("input", "output", "inout", "wire", "reg", "logic")]
            if names:
                return names, "final netlist header"
    return [], "none"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--report-dir", required=True)
    ap.add_argument("--design", required=True)
    ap.add_argument("--top", default="")
    ap.add_argument("--max-pads", type=int, default=64)
    ap.add_argument("--pad-len-um", type=float, default=6.0)
    ap.add_argument("--pad-wid-um", type=float, default=2.4)
    args = ap.parse_args()

    report_dir = Path(args.report_dir).resolve()
    design = args.design
    # The core GDS is deliberately NOT copied into the iCloud report dir; its
    # path is recorded in metrics.json (artefacts) - read it from there.
    core_gds = report_dir / (design + ".gds")
    if not core_gds.is_file():
        cands = sorted(report_dir.glob("*_core.gds"))
        if cands:
            core_gds = cands[0]
    if not core_gds.is_file():
        mp = report_dir / "metrics.json"
        if mp.is_file():
            try:
                for art in json.load(open(mp)).get("artefacts", []):
                    if art.get("file", "").endswith("6_final.gds"):
                        p = Path(art["path"])
                        if p.is_file():
                            core_gds = p
                            break
            except Exception:
                pass
    if not core_gds.is_file():
        print("[FRAME] no core GDS found (run the flow to gds first) - skip")
        return 0

    ports, port_src = read_ports(report_dir, design, args.top or design)
    n = len(ports)
    print("[FRAME] %s : %d ports from %s, core GDS %s" % (design, n, port_src, core_gds.name))
    if n == 0:
        print("[FRAME] no port list available - skip (no fictional padframe)")
        return 0
    if n > args.max_pads:
        print("[FRAME] SKIP: %d ports > --max-pads %d. A pad ring for a %d-pin block is "
              "not meaningful in this exploratory ASIC run; the core GDS is the deliverable."
              % (n, args.max_pads, n))
        return 0

    layout_core = pya.Layout()
    layout_core.read(str(core_gds))
    orig_top = layout_core.top_cell()
    dbu = layout_core.dbu
    core_w = orig_top.bbox().width() * dbu
    core_h = orig_top.bbox().height() * dbu
    print("[FRAME] core %.3f x %.3f um" % (core_w, core_h))

    pad_len_um = args.pad_len_um
    pad_wid_um = args.pad_wid_um
    channel_um = 3.5
    seal_width_um = 1.5
    seal_margin_um = 1.5

    margin_um = seal_width_um + seal_margin_um + pad_len_um + channel_um
    chip_w = core_w + 2 * margin_um
    chip_h = core_h + 2 * margin_um

    chip = pya.Layout()
    chip.dbu = dbu
    l_m1 = chip.layer(19, 0)
    l_m2 = chip.layer(20, 0)
    l_m3 = chip.layer(30, 0)
    l_m4 = chip.layer(40, 0)
    l_m5 = chip.layer(50, 0)
    l_m6 = chip.layer(60, 0)
    l_m7 = chip.layer(70, 0)
    l_pad = chip.layer(97, 0)
    l_text = chip.layer(60, 2)
    l_bbox = chip.layer(235, 0)

    chip_top = chip.create_cell("%s_chip" % design)
    core_cell = chip.create_cell("%s_core" % design)
    core_cell.copy_tree(orig_top)

    x_off = um_to_dbu(margin_um, dbu)
    y_off = um_to_dbu(margin_um, dbu)
    chip_top.insert(pya.CellInstArray(core_cell.cell_index(), pya.Trans(x_off, y_off)))
    c_x1, c_y1 = x_off, y_off
    c_x2 = x_off + orig_top.bbox().width()
    c_y2 = y_off + orig_top.bbox().height()

    total_w = um_to_dbu(chip_w, dbu)
    total_h = um_to_dbu(chip_h, dbu)
    seal_w = um_to_dbu(seal_width_um, dbu)
    chamfer = um_to_dbu(2.5, dbu)

    ring = make_chamfered_ring(0, 0, total_w, total_h, seal_w, chamfer)
    for l in (l_m1, l_m2, l_m3, l_m4, l_m5, l_m6, l_m7):
        chip_top.shapes(l).insert(ring)

    inner_gap = um_to_dbu(0.6, dbu)
    guard_w = um_to_dbu(0.6, dbu)
    guard = make_chamfered_ring(seal_w + inner_gap, seal_w + inner_gap,
                                total_w - seal_w - inner_gap, total_h - seal_w - inner_gap,
                                guard_w, max(0, chamfer - seal_w - inner_gap))
    for l in (l_m2, l_m4, l_m6):
        chip_top.shapes(l).insert(guard)

    pr_x1 = seal_w + um_to_dbu(seal_margin_um, dbu)
    pr_y1 = seal_w + um_to_dbu(seal_margin_um, dbu)
    pr_x2 = total_w - pr_x1
    pr_y2 = total_h - pr_y1

    pad_len = um_to_dbu(pad_len_um, dbu)
    pad_wid = um_to_dbu(pad_wid_um, dbu)
    pad_chm = um_to_dbu(0.6, dbu)
    trace_w = um_to_dbu(0.3, dbu)

    def add_pad(px1, py1, px2, py2, name, side):
        body = make_chamfered_box(px1, py1, px2, py2, pad_chm)
        chip_top.shapes(l_m5).insert(body)
        chip_top.shapes(l_m6).insert(body)
        inset = um_to_dbu(0.4, dbu)
        top_metal = make_chamfered_box(px1 + inset, py1 + inset, px2 - inset, py2 - inset,
                                      max(0, pad_chm - inset))
        chip_top.shapes(l_pad).insert(top_metal)
        chip_top.shapes(l_m7).insert(top_metal)
        cx, cy = (px1 + px2) // 2, (py1 + py2) // 2
        chip_top.shapes(l_text).insert(pya.Text(name, cx, cy))
        if side == "south":
            chip_top.shapes(l_m4).insert(pya.Box(cx - trace_w // 2, py2, cx + trace_w // 2, c_y1))
        elif side == "north":
            chip_top.shapes(l_m4).insert(pya.Box(cx - trace_w // 2, c_y2, cx + trace_w // 2, py1))
        elif side == "west":
            chip_top.shapes(l_m5).insert(pya.Box(px2, cy - trace_w // 2, c_x1, cy + trace_w // 2))
        else:
            chip_top.shapes(l_m5).insert(pya.Box(c_x2, cy - trace_w // 2, px1, cy + trace_w // 2))

    # power/ground pads are added to the pin list, keeping the same numbering
    per_side = (n + 1) // 2
    sides = {"south": [], "north": [], "west": [], "east": []}
    order = ["south", "north", "west", "east"]
    for i, name in enumerate(ports):
        sides[order[i % 4]].append(name)
    sides["south"].append("VSS_CORE")
    sides["north"].append("VDD_CORE")

    span_x = pr_x2 - pr_x1 - 2 * pad_len
    span_y = pr_y2 - pr_y1 - 2 * pad_len
    for side in ("south", "north", "west", "east"):
        names = sides[side]
        if side in ("south", "north"):
            step = span_x // (len(names) + 1)
            for i, nm in enumerate(names):
                px = pr_x1 + pad_len + step * (i + 1)
                if side == "south":
                    add_pad(px - pad_wid // 2, pr_y1, px + pad_wid // 2, pr_y1 + pad_len, nm, "south")
                else:
                    add_pad(px - pad_wid // 2, pr_y2 - pad_len, px + pad_wid // 2, pr_y2, nm, "north")
        else:
            step = span_y // (len(names) + 1)
            for i, nm in enumerate(names):
                py = pr_y1 + pad_len + step * (i + 1)
                if side == "west":
                    add_pad(pr_x1, py - pad_wid // 2, pr_x1 + pad_len, py + pad_wid // 2, nm, "west")
                else:
                    add_pad(pr_x2 - pad_len, py - pad_wid // 2, pr_x2, py + pad_wid // 2, nm, "east")

    c_pad = pad_len
    for cname, (cx1, cy1, cx2, cy2) in {
        "SW": (pr_x1, pr_y1, pr_x1 + c_pad, pr_y1 + c_pad),
        "SE": (pr_x2 - c_pad, pr_y1, pr_x2, pr_y1 + c_pad),
        "NE": (pr_x2 - c_pad, pr_y2 - c_pad, pr_x2, pr_y2),
        "NW": (pr_x1, pr_y2 - c_pad, pr_x1 + c_pad, pr_y2),
    }.items():
        cbox = make_chamfered_box(cx1, cy1, cx2, cy2, pad_chm * 2)
        for l in (l_m5, l_m6, l_pad):
            chip_top.shapes(l).insert(cbox)
        chip_top.shapes(l_text).insert(pya.Text(cname, (cx1 + cx2) // 2, (cy1 + cy2) // 2))

    chip_top.shapes(l_bbox).insert(make_chamfered_box(0, 0, total_w, total_h, chamfer))

    out = report_dir / (design + "_chip_with_io_frame.gds")
    chip.write(str(out))
    meta = {
        "design": design, "core_gds": core_gds.name, "out_gds": out.name,
        "ports": n, "port_source": port_src, "pads": n + 2,
        "core_um": [round(core_w, 3), round(core_h, 3)],
        "chip_um": [round(chip_w, 3), round(chip_h, 3)],
        "layers": {"seal": [19, 20, 30, 40, 50, 60, 70], "pad_open": [97, 0],
                   "boundary": [235, 0], "text": [60, 2]},
        "note": "illustrative padframe/seal ring, not a DRC-clean pad ring; the core GDS is unchanged",
    }
    (report_dir / "raw_reports" / "io_frame.json").write_text(json.dumps(meta, indent=2))
    print("[FRAME] wrote %s (%.2f x %.2f um, %d pads)" % (out.name, chip_w, chip_h, n + 2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
