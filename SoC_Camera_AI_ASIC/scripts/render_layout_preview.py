#!/usr/bin/env python3
"""
render_layout_preview.py - vector SVG preview of <design>_chip_with_io_frame.gds
(core + I/O padframe + 45-degree chamfered seal ring).

  python3 scripts/render_layout_preview.py --report-dir Report-OpenROAD/<tier> \
          --design <tier> [--top <module>]
"""

import argparse
import json
import sys
from pathlib import Path
import klayout.db as pya

def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--report-dir", required=True)
    ap.add_argument("--design", required=True)
    ap.add_argument("--top", default="")
    args = ap.parse_args()
    report_dir = Path(args.report_dir).resolve()
    gds_path = report_dir / (args.design + "_chip_with_io_frame.gds")
    raw_dir  = report_dir / "raw_reports"
    raw_dir.mkdir(parents=True, exist_ok=True)

    out_svg = raw_dir / "final_chip_with_io_frame.svg"

    if not gds_path.is_file():
        print(f"[RENDER] no framed GDS ({gds_path.name}) - skip")
        return 0
    frame_meta = {}
    meta_p = raw_dir / "io_frame.json"
    if meta_p.is_file():
        try:
            frame_meta = json.load(open(meta_p))
        except Exception:
            frame_meta = {}

    print(f"[INFO] Loading {gds_path} to render vector SVG...")
    layout = pya.Layout()
    layout.read(str(gds_path))
    top = layout.top_cell()
    bbox = top.bbox()

    view_size = 1200
    margin = 50
    draw_size = view_size - 2 * margin
    scale = draw_size / max(bbox.width(), bbox.height())

    def to_svg(x, y):
        sx = margin + (x - bbox.left) * scale
        sy = view_size - (margin + (y - bbox.bottom) * scale)
        return f"{sx:.1f},{sy:.1f}"

    # Palette
    layer_styles = {
        (19, 0):  'fill="#4a90e2" fill-opacity="0.5" stroke="#357abd" stroke-width="0.5"',  # M1
        (20, 0):  'fill="#00b4d8" fill-opacity="0.6" stroke="#0077b6" stroke-width="0.5"',  # M2
        (30, 0):  'fill="#2ec4b6" fill-opacity="0.6" stroke="#009688" stroke-width="0.5"',  # M3
        (40, 0):  'fill="#ff9f1c" fill-opacity="0.7" stroke="#e07a5f" stroke-width="0.5"',  # M4
        (50, 0):  'fill="#b5179e" fill-opacity="0.7" stroke="#7209b7" stroke-width="0.6"',  # M5
        (60, 0):  'fill="#f72585" fill-opacity="0.8" stroke="#b5179e" stroke-width="0.8"',  # M6
        (70, 0):  'fill="#ffd166" fill-opacity="0.85" stroke="#e09f3e" stroke-width="1.0"', # M7 / Pad Ring
        (97, 0):  'fill="#ffe066" fill-opacity="0.9" stroke="#f4a261" stroke-width="1.2"',  # Top Bonding Pad
        (235, 0): 'fill="none" stroke="#00f5d4" stroke-width="2.5" stroke-dasharray="8,4"', # PR Boundary
    }

    svg_elements = []
    svg_elements.append(f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {view_size} {view_size}" width="100%" height="100%" style="background:#0b0f19; font-family:-apple-system,BlinkMacSystemFont,Segoe UI,Helvetica,Arial,sans-serif;">')

    # Background grid
    svg_elements.append('<defs>')
    svg_elements.append('  <pattern id="grid" width="40" height="40" patternUnits="userSpaceOnUse">')
    svg_elements.append('    <path d="M 40 0 L 0 0 0 40" fill="none" stroke="#162032" stroke-width="0.8"/>')
    svg_elements.append('  </pattern>')
    svg_elements.append('</defs>')
    svg_elements.append(f'<rect width="{view_size}" height="{view_size}" fill="url(#grid)" />')

    # Render Core child instances
    for inst in top.each_inst():
        child = inst.cell
        trans = inst.trans
        for li in layout.layer_indices():
            info = layout.get_info(li)
            style = layer_styles.get((info.layer, info.datatype), 'fill="#3a506b" fill-opacity="0.3"')
            for shape in child.each_shape(li):
                if shape.is_polygon() or shape.is_box():
                    poly = shape.polygon if shape.is_polygon() else pya.Polygon(shape.box)
                    t_poly = poly.transformed(trans)
                    pts = " ".join([to_svg(pt.x, pt.y) for pt in t_poly.each_point_hull()])
                    if pts:
                        svg_elements.append(f'  <polygon points="{pts}" {style} />')

    # Render Top shapes (Padframe, Seal Ring, Connecting traces)
    for li in layout.layer_indices():
        info = layout.get_info(li)
        pair = (info.layer, info.datatype)
        style = layer_styles.get(pair, 'fill="#6c757d" fill-opacity="0.5"')
        for shape in top.each_shape(li):
            if shape.is_polygon() or shape.is_box():
                poly = shape.polygon if shape.is_polygon() else pya.Polygon(shape.box)
                pts = " ".join([to_svg(pt.x, pt.y) for pt in poly.each_point_hull()])
                if pts:
                    svg_elements.append(f'  <polygon points="{pts}" {style} />')

    # Render Text Labels
    for shape in top.each_shape(layout.layer(60, 2)):
        if shape.is_text():
            txt = shape.text
            sx = margin + (txt.x - bbox.left) * scale
            sy = view_size - (margin + (txt.y - bbox.bottom) * scale)
            svg_elements.append(f'  <text x="{sx:.1f}" y="{sy:.1f}" fill="#ffffff" font-size="10" font-weight="600" text-anchor="middle" dominant-baseline="central">{txt.string}</text>')

    # HUD Banner (values from the frame metadata, no hardcoded numbers)
    core_um = frame_meta.get("core_um") or [0, 0]
    chip_um = frame_meta.get("chip_um") or [0, 0]
    npads = frame_meta.get("pads", 0)
    design = args.design
    svg_elements.append(f'  <rect x="25" y="20" width="640" height="65" rx="8" fill="#111927" fill-opacity="0.85" stroke="#1f2d42" stroke-width="1.5" />')
    svg_elements.append(f'  <text x="40" y="44" fill="#00f5d4" font-size="16" font-weight="700">{design} — chip with I/O padframe &amp; seal ring (ASAP7)</text>')
    svg_elements.append(f'  <text x="40" y="68" fill="#94a3b8" font-size="12">Chip: {chip_um[0]:.1f} × {chip_um[1]:.1f} μm | Core: {core_um[0]:.1f} × {core_um[1]:.1f} μm | {npads} chamfered pads | 45° seal ring</text>')

    # Legend
    svg_elements.append(f'  <rect x="{view_size - 260}" y="20" width="235" height="110" rx="8" fill="#111927" fill-opacity="0.85" stroke="#1f2d42" stroke-width="1.5" />')
    svg_elements.append(f'  <text x="{view_size - 245}" y="42" fill="#e2e8f0" font-size="13" font-weight="600">Chú thích các lớp (Layers):</text>')
    svg_elements.append(f'  <circle cx="{view_size - 235}" cy="60" r="5" fill="#ffe066" /><text x="{view_size - 220}" y="64" fill="#cbd5e1" font-size="11">Bonding Pads (45° Chamfer)</text>')
    svg_elements.append(f'  <circle cx="{view_size - 235}" cy="78" r="5" fill="#f72585" /><text x="{view_size - 220}" y="82" fill="#cbd5e1" font-size="11">Seal Ring (45° Outer Bevel)</text>')
    svg_elements.append(f'  <circle cx="{view_size - 235}" cy="96" r="5" fill="#4a90e2" /><text x="{view_size - 220}" y="100" fill="#cbd5e1" font-size="11">Core std cells (M1-M5)</text>')
    svg_elements.append(f'  <circle cx="{view_size - 235}" cy="114" r="5" fill="#00f5d4" /><text x="{view_size - 220}" y="118" fill="#cbd5e1" font-size="11">PR boundary ({chip_um[0]:.1f} μm)</text>')

    # Scale Bar (10 um)
    bar_um = 10.0
    bar_len = (bar_um / layout.dbu) * scale
    bx = 30
    by = view_size - 30
    svg_elements.append(f'  <line x1="{bx}" y1="{by}" x2="{bx + bar_len:.1f}" y2="{by}" stroke="#00f5d4" stroke-width="3" />')
    svg_elements.append(f'  <text x="{bx}" y="{by - 10}" fill="#00f5d4" font-size="12" font-weight="600">Thước đo: 10 μm</text>')

    svg_elements.append('</svg>')

    with open(out_svg, "w") as f:
        f.write("\n".join(svg_elements))

    print(f"[RENDER] SVG saved to: {out_svg}")
    return 0

if __name__ == "__main__":
    sys.exit(main())
