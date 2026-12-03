#!/usr/bin/env python3
"""Generate P8-04 preprocess golden vectors (session RTL-S2-PREPROCESS-P8-04).

The freeze is INTEGRATION_ADDENDUM.md section 17.  The arithmetic is the one in
Verification/oracle/preprocess_ref.py; this script only adds the fit/content
rectangle wrapper and the file packing.  It never writes the oracle or any
Verification file.

Outputs (written into --out DIR, which is required; there is no default):
  src_frame.hex         57,600 x 256-bit RGB565 camera beats (16 pixels/beat)
  exp_coarse.hex        23,040 x 256-bit S8 CHW beats
  exp_helmet.hex           864 x 256-bit S8 CHW beats
  exp_plate_id.hex       2,304 x 256-bit S8 CHW beats (identity homography)
  exp_plate_homo.hex     2,304 x 256-bit S8 CHW beats (perspective homography)
  exp_ocr.hex              160 x 256-bit S8 CHW beats
  vectors.json           configuration + counts + SHA-256 of every file

Usage:
  python3 -B tools/gen_preprocess_vectors.py --out DIR [--check-oracle]
"""
import argparse
import hashlib
import json
import os
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.abspath(os.path.join(HERE, "..", "..", ".."))
ORACLE_DIR = os.path.join(REPO, "Verification", "oracle")
sys.path.insert(0, ORACLE_DIR)
import preprocess_ref as ref  # noqa: E402  (read-only import)

SRC_W = 1280
SRC_H = 720
BEAT_PIX = 16


# ---------------------------------------------------------------- source frame
def rgb565_at(x, y):
    v = (x * 1973 + y * 9277 + (((x * 31) ^ (y * 17)) * 13)) & 0xFFFF
    v ^= (v >> 7) & 0x01FF
    if x == 0 and y == 0:
        v = 0xFFFF
    elif x == 1 and y == 0:
        v = 0x0000
    elif x == 2 and y == 0:
        v = 0x7BEF
    elif x == 3 and y == 0:
        v = 0x001F
    elif x == 4 and y == 0:
        v = 0x07E0
    elif x == 5 and y == 0:
        v = 0xF800
    return v & 0xFFFF


def build_rgb888():
    """Flat bytearray RGB888, index (y*SRC_W + x)*3."""
    img = bytearray(SRC_W * SRC_H * 3)
    for y in range(SRC_H):
        row = y * SRC_W * 3
        base = y * 9277
        for x in range(SRC_W):
            v = (x * 1973 + base + (((x * 31) ^ (y * 17)) * 13)) & 0xFFFF
            v ^= (v >> 7) & 0x01FF
            if y == 0 and x < 6:
                v = (0xFFFF, 0x0000, 0x7BEF, 0x001F, 0x07E0, 0xF800)[x]
            r5 = (v >> 11) & 0x1F
            g6 = (v >> 5) & 0x3F
            b5 = v & 0x1F
            i = row + x * 3
            img[i] = (r5 << 3) | (r5 >> 2)
            img[i + 1] = (g6 << 2) | (g6 >> 4)
            img[i + 2] = (b5 << 3) | (b5 >> 2)
    return img


def write_source_hex(path):
    lines = []
    for y in range(SRC_H):
        for bx in range(SRC_W // BEAT_PIX):
            beat = 0
            x0 = bx * BEAT_PIX
            for i in range(BEAT_PIX):
                beat |= rgb565_at(x0 + i, y) << (16 * i)
            lines.append("%064x" % beat)
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")
    return len(lines)


# ---------------------------------------------------------------- freeze helpers
def content_dims(crop_w, crop_h, sx, sy):
    cw = (crop_w * 256 + sx // 2) // sx
    ch = (crop_h * 256 + sy // 2) // sy
    return cw, ch


def fit_scale(crop_w, crop_h, dst_w, dst_h):
    fx = (crop_w * 256 + dst_w - 1) // dst_w
    fy = (crop_h * 256 + dst_h - 1) // dst_h
    return max(fx, fy)


def rne_half_up_signed(value, shift):
    return ref.rne_shift(value, shift)


def bilinear_u8(img, cfg):
    sw = cfg["crop_w"]
    sh = cfg["crop_h"]
    dw = cfg["dst_w"]
    dh = cfg["dst_h"]
    sx = cfg["scale_x_q8"]
    sy = cfg["scale_y_q8"]
    cw = cfg["content_w"]
    ch = cfg["content_h"]
    left = (dw - cw) >> 1
    top = (dh - ch) >> 1
    cx0 = cfg["crop_x"]
    cy0 = cfg["crop_y"]
    # per-destination-x column map
    xmap = []
    for x in range(dw):
        if x < left or x >= left + cw:
            xmap.append(None)
            continue
        dx = x - left
        cx = (2 * dx + 1) * sx - 256
        ix = cx >> 9
        fx = cx & 511
        if ix >= sw - 1 and fx:
            ix, fx = sw - 1, 0
        if ix < 0 or ix >= sw:
            xmap.append(None)
            continue
        x1 = min(ix + 1, sw - 1)
        xmap.append((ix, fx, x1))
    ymap = []
    for y in range(dh):
        if y < top or y >= top + ch:
            ymap.append(None)
            continue
        dy = y - top
        cy = (2 * dy + 1) * sy - 256
        iy = cy >> 9
        fy = cy & 511
        if iy >= sh - 1 and fy:
            iy, fy = sh - 1, 0
        if iy < 0 or iy >= sh:
            ymap.append(None)
            continue
        y1 = min(iy + 1, sh - 1)
        ymap.append((iy, fy, y1))

    out = bytearray(dw * dh * 3)
    for c in range(3):
        plane = c * dw * dh
        for y in range(dh):
            ym = ymap[y]
            if ym is None:
                out[plane + y * dw: plane + y * dw + dw] = bytes([128]) * dw
                continue
            iy, fy, y1 = ym
            wy0 = (512 - fy)
            wy1 = fy
            r0 = cy0 + iy
            r1 = cy0 + y1
            base0 = r0 * SRC_W
            base1 = r1 * SRC_W
            row_out = plane + y * dw
            for x in range(dw):
                xm = xmap[x]
                if xm is None:
                    out[row_out + x] = 128
                    continue
                ix, fx, x1 = xm
                p00 = img[(base0 + cx0 + ix) * 3 + c]
                p10 = img[(base0 + cx0 + x1) * 3 + c]
                p01 = img[(base1 + cx0 + ix) * 3 + c]
                p11 = img[(base1 + cx0 + x1) * 3 + c]
                acc = (p00 * (512 - fx) * wy0 + p10 * fx * wy0 +
                       p01 * (512 - fx) * wy1 + p11 * fx * wy1)
                out[row_out + x] = rne_half_up_signed(acc, 18)
    return out


def nearest_rgb(img, cfg):
    sw = cfg["crop_w"]
    sh = cfg["crop_h"]
    dw = cfg["dst_w"]
    dh = cfg["dst_h"]
    cw = cfg["content_w"]
    ch = cfg["content_h"]
    left = (dw - cw) >> 1
    top = (dh - ch) >> 1
    cx0 = cfg["crop_x"]
    cy0 = cfg["crop_y"]
    sx_lut = [((2 * d + 1) * sw) // (2 * cw) for d in range(cw)]
    sy_lut = [((2 * d + 1) * sh) // (2 * ch) for d in range(ch)]
    out = bytearray(dw * dh * 3)
    pad = bytes([128, 128, 128])
    for y in range(dh):
        dy = y - top
        in_y = 0 <= dy < ch
        for x in range(dw):
            dx = x - left
            i = (y * dw + x) * 3
            if not in_y or dx < 0 or dx >= cw:
                out[i:i + 3] = pad
                continue
            sx = sx_lut[dx]
            sy = sy_lut[dy]
            j = ((cy0 + sy) * SRC_W + cx0 + sx) * 3
            out[i] = img[j]
            out[i + 1] = img[j + 1]
            out[i + 2] = img[j + 2]
    return out


def gray_plane(rgb, dw, dh):
    out = bytearray(dw * dh)
    for i in range(dw * dh):
        r = rgb[i * 3]
        g = rgb[i * 3 + 1]
        b = rgb[i * 3 + 2]
        out[i] = (77 * r + 150 * g + 29 * b + 128) >> 8
    return out


def plate_rectify(rgb, dw, dh, homo):
    out = bytearray(dw * dh * 3)
    pad = bytes([128, 128, 128])
    for y in range(dh):
        for x in range(dw):
            p = ref.homography_q16_16(x, y, homo)
            i = (y * dw + x) * 3
            if p is None:
                out[i:i + 3] = pad
                continue
            hx, hy = p
            if hx < 0 or hy < 0 or hx >= dw or hy >= dh:
                out[i:i + 3] = pad
                continue
            j = (hy * dw + hx) * 3
            out[i] = rgb[j]
            out[i + 1] = rgb[j + 1]
            out[i + 2] = rgb[j + 2]
    return out


def to_s8_planes(planes):
    """planes: list of bytearray U8 (one per channel) -> flat S8 bytearray CHW."""
    total = sum(len(p) for p in planes)
    out = bytearray(total)
    off = 0
    for p in planes:
        for i, v in enumerate(p):
            out[off + i] = v ^ 0x80
        off += len(p)
    return out


def write_beat_hex(path, data):
    n = len(data) // 32
    assert len(data) % 32 == 0, (path, len(data))
    lines = []
    for b in range(n):
        beat = 0
        base = b * 32
        for j in range(32):
            beat |= data[base + j] << (8 * j)
        lines.append("%064x" % beat)
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")
    return n


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


# ---------------------------------------------------------------- oracle cross-check
def check_oracle(img):
    """Compare the frozen wrappers with the oracle functions on small cases."""
    checks = 0
    errors = 0

    def ck(cond, msg):
        nonlocal checks, errors
        checks += 1
        if not cond:
            errors += 1
            print("VECGEN: MISMATCH " + msg)

    # bilinear: 8x8 window at (17, 11), scale 2.0, destination 4x4 content
    sw = sh = 8
    sx = sy = 512
    cw = (sw * 256 + 256) // 512
    ch = (sh * 256 + 256) // 512
    cw, ch = 4, 4
    left = top = 0
    cfg = dict(crop_w=sw, crop_h=sh, dst_w=cw, dst_h=ch, scale_x_q8=sx,
               scale_y_q8=sy, content_w=cw, content_h=ch, crop_x=17,
               crop_y=11)
    frozen = bilinear_u8(img, cfg)
    for c in range(3):
        plane = [[img[((11 + yy) * SRC_W + 17 + xx) * 3 + c]
                  for xx in range(sw)] for yy in range(sh)]
        o = ref.bilinear_half_pixel_q8(plane, sw, sh, cw, ch, sx, sy, 0, 0)
        for y in range(ch):
            for x in range(cw):
                ck(frozen[c * cw * ch + y * cw + x] == o[y][x],
                   "bilinear freeze vs oracle c=%d x=%d y=%d" % (c, x, y))
    # nearest
    sw, sh = 7, 5
    cw, ch = 3, 2
    cfg = dict(crop_w=sw, crop_h=sh, dst_w=cw, dst_h=ch, scale_x_q8=600,
               scale_y_q8=700, content_w=cw, content_h=ch, crop_x=3,
               crop_y=2)
    frozen = nearest_rgb(img, cfg)
    for c in range(3):
        plane = [[img[((2 + yy) * SRC_W + 3 + xx) * 3 + c]
                  for xx in range(sw)] for yy in range(sh)]
        o = ref.nearest_center(plane, sw, sh, cw, ch)
        for y in range(ch):
            for x in range(cw):
                ck(frozen[(y * cw + x) * 3 + c] == o[y][x],
                   "nearest freeze vs oracle c=%d x=%d y=%d" % (c, x, y))
    # gray
    for r, g, b in ((0, 0, 0), (255, 255, 255), (255, 0, 0), (0, 255, 0),
                    (0, 0, 255), (17, 93, 201)):
        ck(((77 * r + 150 * g + 29 * b + 128) >> 8) == ref.gray_ocr(r, g, b),
           "gray formula")
    # homography is the oracle function, checked directly
    ident = (1 << 16, 0, 0, 0, 1 << 16, 0, 0, 0)
    ck(ref.homography_q16_16(10, 20, ident) == (10, 20), "homography identity")

    if errors:
        print("VECGEN: oracle check FAIL checks=%d errors=%d" % (checks, errors))
        return False
    print("VECGEN: oracle check PASS checks=%d errors=0" % checks)
    return True


# ---------------------------------------------------------------- main
def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", required=True,
                    help="output directory for the hex vectors (no default)")
    ap.add_argument("--check-oracle", action="store_true")
    args = ap.parse_args()
    os.makedirs(args.out, exist_ok=True)

    print("VECGEN: building 1280x720 RGB565/RGB888 source")
    img = build_rgb888()
    n_src = write_source_hex(os.path.join(args.out, "src_frame.hex"))
    assert n_src == 57600, n_src

    if args.check_oracle and not check_oracle(img):
        return 2

    models = {}

    # ---- coarse 1280x720 -> 640x384, bilinear, scale 2.0
    crop = dict(crop_x=0, crop_y=0, crop_w=1280, crop_h=720,
                dst_w=640, dst_h=384)
    sx = fit_scale(crop["crop_w"], crop["crop_h"], crop["dst_w"], crop["dst_h"])
    sy = sx
    cw, ch = content_dims(crop["crop_w"], crop["crop_h"], sx, sy)
    cfg = dict(crop, scale_x_q8=sx, scale_y_q8=sy, content_w=cw, content_h=ch)
    print("VECGEN: coarse content=%dx%d left=%d top=%d scale=%d" %
          (cw, ch, (cfg["dst_w"] - cw) >> 1, (cfg["dst_h"] - ch) >> 1, sx))
    rgb = bilinear_u8(img, cfg)
    # bilinear_u8 returns planar CHW already; do not stride by 3.
    n = cfg["dst_w"] * cfg["dst_h"]
    planes = [bytearray(rgb[0:n]), bytearray(rgb[n:2*n]), bytearray(rgb[2*n:3*n])]
    data = to_s8_planes(planes)
    n = write_beat_hex(os.path.join(args.out, "exp_coarse.hex"), data)
    models["coarse"] = dict(cfg, model=0, beats=n, bytes=len(data),
                            homography=None)

    # ---- helmet crop 300x200 -> 96x96 nearest (odd ratio + top pad)
    crop = dict(crop_x=100, crop_y=50, crop_w=300, crop_h=200,
                dst_w=96, dst_h=96)
    sx = fit_scale(crop["crop_w"], crop["crop_h"], crop["dst_w"], crop["dst_h"])
    sy = sx
    cw, ch = content_dims(crop["crop_w"], crop["crop_h"], sx, sy)
    cfg = dict(crop, scale_x_q8=sx, scale_y_q8=sy, content_w=cw, content_h=ch)
    print("VECGEN: helmet content=%dx%d left=%d top=%d scale=%d" %
          (cw, ch, (cfg["dst_w"] - cw) >> 1, (cfg["dst_h"] - ch) >> 1, sx))
    rgb = nearest_rgb(img, cfg)
    planes = [bytearray(rgb[c::3]) for c in range(3)]
    data = to_s8_planes(planes)
    n = write_beat_hex(os.path.join(args.out, "exp_helmet.hex"), data)
    models["helmet"] = dict(cfg, model=1, beats=n, bytes=len(data),
                            homography=None)

    # ---- plate crop 320x200 -> 192x128 nearest + pad, then homography
    crop = dict(crop_x=700, crop_y=300, crop_w=320, crop_h=200,
                dst_w=192, dst_h=128)
    sx = fit_scale(crop["crop_w"], crop["crop_h"], crop["dst_w"], crop["dst_h"])
    sy = sx
    cw, ch = content_dims(crop["crop_w"], crop["crop_h"], sx, sy)
    cfg = dict(crop, scale_x_q8=sx, scale_y_q8=sy, content_w=cw, content_h=ch)
    print("VECGEN: plate content=%dx%d left=%d top=%d scale=%d" %
          (cw, ch, (cfg["dst_w"] - cw) >> 1, (cfg["dst_h"] - ch) >> 1, sx))
    inter = nearest_rgb(img, cfg)
    ident = (1 << 16, 0, 0, 0, 1 << 16, 0, 0, 0)
    homo = (63000, 2000, 32768, -1500, 64000, 16384, 60, 90)
    for name, h in (("exp_plate_id.hex", ident), ("exp_plate_homo.hex", homo)):
        rgb = plate_rectify(inter, cfg["dst_w"], cfg["dst_h"], h)
        planes = [bytearray(rgb[c::3]) for c in range(3)]
        data = to_s8_planes(planes)
        n = write_beat_hex(os.path.join(args.out, name), data)
        models["plate_" + ("id" if h is ident else "homo")] = dict(
            cfg, model=2, beats=n, bytes=len(data), homography=list(h))
    # intermediate is the same for both plate runs
    inter_planes = [bytearray(inter[c::3]) for c in range(3)]
    models["plate_intermediate"] = dict(cfg, model=2,
                                        bytes=len(inter))

    # ---- OCR crop 420x90 -> 160x32 nearest (left pad 5, odd content width)
    crop = dict(crop_x=800, crop_y=400, crop_w=420, crop_h=90,
                dst_w=160, dst_h=32)
    sx = fit_scale(crop["crop_w"], crop["crop_h"], crop["dst_w"], crop["dst_h"])
    sy = sx
    cw, ch = content_dims(crop["crop_w"], crop["crop_h"], sx, sy)
    cfg = dict(crop, scale_x_q8=sx, scale_y_q8=sy, content_w=cw, content_h=ch)
    print("VECGEN: ocr content=%dx%d left=%d top=%d scale=%d" %
          (cw, ch, (cfg["dst_w"] - cw) >> 1, (cfg["dst_h"] - ch) >> 1, sx))
    rgb = nearest_rgb(img, cfg)
    gray = gray_plane(rgb, cfg["dst_w"], cfg["dst_h"])
    data = to_s8_planes([gray])
    n = write_beat_hex(os.path.join(args.out, "exp_ocr.hex"), data)
    models["ocr"] = dict(cfg, model=3, beats=n, bytes=len(data),
                         homography=None)

    meta = dict(freeze="INTEGRATION_ADDENDUM.md section 17",
                source=dict(w=SRC_W, h=SRC_H, row_stride=2560,
                            beats=n_src, file="src_frame.hex",
                            sha256=sha256_file(os.path.join(args.out, "src_frame.hex"))),
                models={})
    for k, v in models.items():
        if "beats" in v:
            fn = {"coarse": "exp_coarse.hex", "helmet": "exp_helmet.hex",
                  "plate_id": "exp_plate_id.hex",
                  "plate_homo": "exp_plate_homo.hex", "ocr": "exp_ocr.hex"}[k]
            v = dict(v)
            v["file"] = fn
            v["sha256"] = sha256_file(os.path.join(args.out, fn))
        meta["models"][k] = v
    with open(os.path.join(args.out, "vectors.json"), "w") as f:
        json.dump(meta, f, indent=1, sort_keys=True)
        f.write("\n")

    print("VECGEN: PASS files=%d dir=%s" % (len(models) + 2, args.out))
    return 0


if __name__ == "__main__":
    sys.exit(main())
