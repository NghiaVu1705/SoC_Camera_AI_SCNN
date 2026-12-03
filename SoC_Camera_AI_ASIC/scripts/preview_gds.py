#!/usr/bin/env python3
"""
preview_gds.py - raster preview (PNG) of a finished GDSII with KLayout.

Batch (headless) KLayout render: full-die overview + a zoomed detail window,
composited into one image with a legend and scale bars.

  python3 scripts/preview_gds.py \
      --gds /path/6_final.gds --out Report-OpenROAD/tier1_csr/gds_preview/tier1_csr_preview.png \
      --title "tier1_csr - eits_p10_csr" --detail-um 1.6

Needs the klayout Python module (klayout.db) and a `klayout` executable - on this
machine that is the Python wrapper in OpenROAD/Sky130_Workspace/bin, which exposes
LayoutView offscreen. No layout is modified; the GDS is only read.
"""

import argparse
import os
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

import klayout.db as pya
from PIL import Image, ImageDraw, ImageFont

# ASAP7 GDS layer numbers (see platforms/asap7/KLayout/asap7.lyt lefdef map)
LAYER_NAMES = {
    (1, 0): "Nwell", (2, 0): "Pwell", (3, 0): "Fin", (7, 0): "GATE (PO)",
    (10, 0): "SDT", (11, 0): "COMP (OD)", (12, 0): "Poly res", (13, 0): "Nwell res",
    (16, 0): "SDT res", (17, 0): "M0", (18, 0): "V0", (19, 0): "M1", (20, 0): "M2",
    (21, 0): "V1", (25, 0): "V2", (30, 0): "M3", (35, 0): "V3", (40, 0): "M4",
    (45, 0): "V4", (50, 0): "M5", (55, 0): "V5", (60, 0): "M6", (65, 0): "V6",
    (70, 0): "M7", (75, 0): "V7", (80, 0): "M8", (85, 0): "V8", (88, 0): "MRDL",
    (90, 0): "M9", (95, 0): "V9", (100, 0): "BOUNDARY", (101, 0): "COMP2",
    (235, 0): "DIEAREA",
}

# Draw order = list order (later = on top). Lower-level layers first.
LAYER_ORDER = [(7, 0), (11, 0), (17, 0), (18, 0), (19, 0), (21, 0), (20, 0), (25, 0),
               (30, 0), (35, 0), (40, 0), (45, 0), (50, 0), (55, 0), (60, 0), (65, 0),
               (70, 0), (75, 0), (80, 0), (85, 0), (88, 0), (90, 0), (95, 0), (100, 0),
               (235, 0)]

# overview shows the routing stack (cells would otherwise dominate at die scale)
OVERVIEW_LAYERS = [(19, 0), (20, 0), (30, 0), (40, 0), (50, 0), (60, 0), (70, 0), (235, 0)]

PALETTE = {
    (7, 0): "#e5484d", (11, 0): "#30a46c", (17, 0): "#8e4ec6", (18, 0): "#7a2e2e",
    (19, 0): "#3e8ce0", (21, 0): "#2a5f96", (20, 0): "#e0b400", (25, 0): "#9c7b00",
    (30, 0): "#35a854", (35, 0): "#20672f", (40, 0): "#b356c9", (45, 0): "#6f2f80",
    (50, 0): "#f08c1e", (55, 0): "#96540f", (60, 0): "#12a8a8", (65, 0): "#0a5f5f",
    (70, 0): "#dc7d7d", (75, 0): "#8a4a4a", (80, 0): "#7f8c99", (85, 0): "#4c565f",
    (88, 0): "#b0bec5", (90, 0): "#d0d0d0", (95, 0): "#7a7a7a", (100, 0): "#ffffff",
    (235, 0): "#00e5ff",
}


def find_klayout(explicit=None):
    cands = [explicit] if explicit else []
    cands += [
        shutil.which("klayout"),
        "/Users/m1/Documents/OpenROAD/Sky130_Workspace/bin/klayout",
        "/usr/local/bin/klayout",
        "/opt/homebrew/bin/klayout",
        "/Applications/klayout.app/Contents/MacOS/klayout",
    ]
    for c in cands:
        if c and os.path.isfile(c) and os.access(c, os.X_OK):
            return c
    return None


RENDER_SCRIPT = r'''
# Injected by preview_gds.py; args after the script path:
#   gds, outdir, W, H, detail_um, cx, cy, lyp_overview, lyp_detail
import sys
import pya

a = sys.argv[4:]            # klayout keeps its own flags in sys.argv
gds, outdir = a[0], a[1]
W = int(a[2]); H = int(a[3]); det = float(a[4]); cx = float(a[5]); cy = float(a[6])
lyp_ov, lyp_det = a[7], a[8]

lv = pya.LayoutView()
lv.load_layout(gds, 0)
lv.max_hier()
try:
    lv.set_config("background-color", "#0d1220")
except Exception:
    pass

# overview: routing metals only, so the die does not read as a wall of colour
# explicit die bbox zoom: zoom_fit() also fits stray cell origins and shrinks the die
lv.load_layer_props(lyp_ov)
bb = lv.active_cellview().layout().top_cell().dbbox()
m = 0.02 * max(bb.width(), bb.height())
lv.zoom_box(pya.DBox(bb.left - m, bb.bottom - m, bb.right + m, bb.top + m))
lv.save_image(outdir + "/overview.png", W, H)

# detail: every layer, so cell internals (fin/poly/CA/M1) are visible
lv.load_layer_props(lyp_det)
half = det / 2.0
lv.zoom_box(pya.DBox(cx - half, cy - half, cx + half, cy + half))
lv.save_image(outdir + "/detail.png", W, H)
print("RENDER_OK")
'''


def write_lyp(path, legend):
    """Temporary layer-properties file: palette + draw order for the renderer."""
    esc = lambda t: (t.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;"))
    out = ['<?xml version="1.0" encoding="utf-8"?>', "<layer-properties>"]
    # KLayout paints later entries on top: base layers first, top metal last
    for (layer, dt), name, col in legend:
        out.append(" <properties>")
        out.append("  <frame-color>%s</frame-color>" % col)
        out.append("  <fill-color>%s</fill-color>" % col)
        out.append("  <frame-brightness>0</frame-brightness>")
        out.append("  <fill-brightness>0</fill-brightness>")
        out.append("  <dither-pattern>I1</dither-pattern>")
        out.append("  <line-style/>")
        out.append("  <valid>true</valid>")
        out.append("  <visible>true</visible>")
        out.append("  <transparent>false</transparent>")
        out.append("  <width/>")
        out.append("  <marked>false</marked>")
        out.append("  <xfill>false</xfill>")
        out.append("  <animation>0</animation>")
        out.append("  <name>%s</name>" % esc(name))
        out.append("  <source>%d/%d@1</source>" % (layer, dt))
        out.append(" </properties>")
    out.append("</layer-properties>")
    Path(path).write_text("\n".join(out))


def font(size, bold=False):
    cands = [
        "/System/Library/Fonts/Supplemental/Arial Bold.ttf" if bold else "/System/Library/Fonts/Supplemental/Arial.ttf",
        "/System/Library/Fonts/Helvetica.ttc",
        "/System/Library/Fonts/SFNS.ttf",
    ]
    for c in cands:
        if os.path.isfile(c):
            try:
                return ImageFont.truetype(c, size)
            except Exception:
                continue
    return ImageFont.load_default()


def composite(overview, detail, meta, out_path):
    OV = 1400
    pad = 34
    header = 152
    W = pad * 3 + OV + 1180
    H = header + OV + 150
    canvas = Image.new("RGB", (W, H), (11, 15, 25))
    d = ImageDraw.Draw(canvas)

    ov = Image.open(overview).convert("RGB").resize((OV, OV), Image.LANCZOS)
    canvas.paste(ov, (pad, header))

    dx, dy = pad * 2 + OV, header
    de = Image.open(detail).convert("RGB").resize((1100, 1100), Image.LANCZOS)
    canvas.paste(de, (dx, dy))

    f_big = font(40, True)
    f_med = font(26)
    f_small = font(22)
    f_tiny = font(19)

    d.text((pad, 22), meta["title"], font=f_big, fill=(230, 240, 255))
    d.text((pad, 72), meta["subtitle"], font=f_small, fill=(140, 160, 185))

    # frame around both views
    d.rectangle([pad - 2, header - 2, pad + OV + 1, header + OV + 1], outline=(40, 55, 75), width=2)
    d.rectangle([dx - 2, dy - 2, dx + 1101, dy + 1101], outline=(40, 55, 75), width=2)

    d.text((pad + 4, header - 32), "full die", font=f_tiny, fill=(120, 200, 220))
    d.text((dx + 4, dy - 32), "zoom %.2f um" % meta["detail_um"], font=f_tiny, fill=(120, 200, 220))

    # metrics block under the detail window
    ty = dy + 1100 + 22
    lines = [
        "die %.2f x %.2f um   |   %d cells   |   GDS %.1f MB" % (
            meta["w"], meta["h"], meta["cells"], meta["mb"]),
        meta["path"],
    ]
    for ln in lines:
        d.text((dx, ty), ln, font=f_small, fill=(150, 170, 195))
        ty += 30

    # legend on the overview bottom
    lx, ly = pad, header + OV + 18
    d.text((lx, ly - 4), "layers:", font=f_small, fill=(150, 170, 195))
    lx += 92
    for (key, name, col) in meta["legend"]:
        d.rectangle([lx, ly + 4, lx + 26, ly + 24], fill=col, outline=(60, 75, 95))
        d.text((lx + 34, ly + 1), name, font=f_tiny, fill=(200, 212, 228))
        lx += 48 + int(d.textlength(name, font=f_tiny))

    # scale bar, overview = full die width across OV px
    um_per_px = meta["w"] / OV
    bar_um = 10.0 if meta["w"] > 40 else 5.0
    bx, by = pad + 20, header + OV - 26
    bl = bar_um / um_per_px
    d.rectangle([bx - 12, by - 34, bx + bl + 12, by + 14], fill=(10, 14, 22))
    d.line([bx, by, bx + bl, by], fill=(0, 229, 255), width=4)
    d.text((bx, by - 32), "%g um" % bar_um, font=f_tiny, fill=(0, 229, 255))

    # scale bar, detail
    um_per_px_d = meta["detail_um"] / 1100
    bar2 = 0.5 if meta["detail_um"] <= 4 else 1.0
    bx2, by2 = dx + 20, dy + 1100 - 26
    bl2 = bar2 / um_per_px_d
    d.rectangle([bx2 - 12, by2 - 34, bx2 + bl2 + 12, by2 + 14], fill=(10, 14, 22))
    d.line([bx2, by2, bx2 + bl2, by2], fill=(0, 229, 255), width=4)
    d.text((bx2, by2 - 32), "%g um" % bar2, font=f_tiny, fill=(0, 229, 255))

    canvas.save(out_path)
    return out_path


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--gds", required=True)
    ap.add_argument("--out", required=True, help="output PNG path")
    ap.add_argument("--title", default="")
    ap.add_argument("--detail-um", type=float, default=2.4)
    ap.add_argument("--size", type=int, default=1800)
    ap.add_argument("--klayout", default=None)
    args = ap.parse_args()

    gds = Path(args.gds).resolve()
    if not gds.is_file():
        print("[FAIL] GDS not found: %s" % gds)
        return 2
    out = Path(args.out).resolve()
    out.parent.mkdir(parents=True, exist_ok=True)

    kl = find_klayout(args.klayout)
    if kl is None:
        print("[BLOCKED] klayout binary not found")
        return 3

    layout = pya.Layout()
    layout.read(str(gds))
    top = layout.top_cell()
    bb = top.dbbox()

    # detail window: centre of the die unless a denser spot is easy to find
    cx, cy = bb.center().x, bb.center().y

    legend = []
    for k in LAYER_ORDER:
        li = layout.find_layer(*k)
        if li is None or li < 0:
            continue
        legend.append((k, LAYER_NAMES.get(k, "%d/%d" % k), PALETTE.get(k, "#808080")))
    # boundary/diearea frames are useful in the overview but clutter the legend
    legend_show = [e for e in legend if e[0] not in ((100, 0), (235, 0))]

    tmp = Path(tempfile.mkdtemp(prefix="gds_preview_"))
    script = tmp / "render.py"
    script.write_text(RENDER_SCRIPT)
    ov_layers = set(OVERVIEW_LAYERS)
    lyp_ov = tmp / "overview.lyp"
    lyp_det = tmp / "detail.lyp"
    write_lyp(lyp_ov, [e for e in legend if e[0] in ov_layers])
    write_lyp(lyp_det, legend)

    cmd = [kl, "-b", "-r", str(script), str(gds), str(tmp), str(args.size), str(args.size),
           str(args.detail_um), str(cx), str(cy), str(lyp_ov), str(lyp_det)]
    r = subprocess.run(cmd, capture_output=True, text=True)
    if "RENDER_OK" not in (r.stdout or ""):
        print("[FAIL] klayout render failed rc=%d" % r.returncode)
        print(r.stdout[-2000:])
        print(r.stderr[-3000:])
        return 4

    meta = {
        "title": args.title or top.name,
        "subtitle": "GDSII: %s   |   top cell %s   |   dbu %.5f um" % (gds.name, top.name, layout.dbu),
        "w": bb.width(), "h": bb.height(),
        "cells": layout.cells(),
        "mb": gds.stat().st_size / 1e6,
        "path": str(gds),
        "detail_um": args.detail_um,
        "legend": legend_show,
    }
    composite(tmp / "overview.png", tmp / "detail.png", meta, out)
    print("[OK] %s" % out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
