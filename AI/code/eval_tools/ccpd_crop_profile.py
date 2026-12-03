"""Column edge profile of rectified CCPD plates (numbers only; no image is shown): mean |dI/dx| per column fraction.
usage: ccpd_crop_profile.py <folder> <n> <out.json>"""
import json, sys
from pathlib import Path
import numpy as np
from PIL import Image
from software.public_data.build_ccpd import parse_name, semantic_corners, plate_text
from software.public_data.build_common import stable_unit
from software.public_data.encoders import rectify_quad
folder, n, out = Path(sys.argv[1]), int(sys.argv[2]), Path(sys.argv[3])
paths = sorted(folder.glob("*.jpg"), key=lambda p: stable_unit(f"profile|{p.name}"))
profiles, used = [], 0
for p in paths:
    if used >= n:
        break
    try:
        box, vertices = parse_name(p.name)
    except ValueError:
        continue
    if plate_text(p.name) is None:
        continue
    with Image.open(p) as im:
        pixels = np.asarray(im.convert("RGB"))
    crop = rectify_quad(pixels, semantic_corners(vertices)).astype(np.float32).mean(axis=2)
    crop = np.asarray(Image.fromarray(crop.astype(np.uint8)).resize((400, 100), Image.BILINEAR), dtype=np.float32)
    band = crop[15:85]                                          # ignore the frame rows
    grad = np.abs(np.diff(band, axis=1)).mean(axis=0)            # 399 columns
    profiles.append(grad / (grad.mean() + 1e-6))
    used += 1
mean = np.mean(profiles, axis=0)
bins = {f"{k / 400:.4f}": round(float(mean[k]), 3) for k in range(0, 160)}
lo = min(range(40, 90), key=lambda k: mean[k])                  # first inter-glyph valley between 10 % and 22.5 %
json.dump({"folder": str(folder), "plates": used, "valley_column_fraction": lo / 400, "profile_first_40pct": bins},
          open(out, "w"), indent=1)
print("plates", used, "valley at", lo / 400)
print(" ".join(f"{k/400:.3f}:{mean[k]:.2f}" for k in range(30, 100, 2)))
