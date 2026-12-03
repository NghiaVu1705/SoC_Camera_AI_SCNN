#!/usr/bin/env python3
"""Reference model for the P10 preprocess contract (VM-03), standard library only.

Implements exactly the four algorithms frozen in Spec section 3.4:
  coarse : RGB565 -> RGB888 bit replication; bilinear half-pixel Q0.8, ONE RNE;
           pad 128; target 3x384x640
  helmet : ROI -> 96x96 nearest; pad 128; target 3x96x96
  plate  : ROI -> 192x128 nearest at the pixel centre; pad 128; then rectify
           with a Q16.16 homography (8 coefficients written by the CPU);
           target 3x128x192
  OCR    : gray = (77R + 150G + 29B + 128) >> 8; fit 160x32; pad 128;
           target 1x32x160

The coarse letterbox crop/scale origin is NOT in the frozen text (the contract
meta field is external to this project). This model therefore takes the
geometry as explicit parameters and refuses to claim bit-exact RTL signoff
until the RTL and the contract meta exist. The arithmetic (Q0.8, RNE once,
pad 128, gray formula, Q16.16 homography) is implemented and self-tested.

Usage: preprocess_ref.py [--selftest]
Exit 0 only when the self-tests pass.
"""
import sys

CHECKS = 0
ERRORS = 0


def check(cond, msg):
    global CHECKS, ERRORS
    CHECKS += 1
    if not cond:
        ERRORS += 1
        print("PREPROC: MISMATCH " + msg)


def rgb565_to_rgb888(p):
    r5 = (p >> 11) & 0x1F
    g6 = (p >> 5) & 0x3F
    b5 = p & 0x1F
    return ((r5 << 3) | (r5 >> 2),
            (g6 << 2) | (g6 >> 4),
            (b5 << 3) | (b5 >> 2))


def gray_ocr(r, g, b):
    return (77 * r + 150 * g + 29 * b + 128) >> 8


def rne_shift(value, shift):
    """RNE on the magnitude; shift==0 returns the value."""
    if shift == 0:
        return value
    neg = value < 0
    mag = -value if neg else value
    q, rem = divmod(mag, 1 << shift)
    half = 1 << (shift - 1)
    if rem > half or (rem == half and (q & 1)):
        q += 1
    return -q if neg else q


def bilinear_half_pixel_q8(src, sw, sh, dw, dh, scale_x_q8, scale_y_q8,
                           origin_x_q8=0, origin_y_q8=0, pad=128):
    """Bilinear with half-pixel sampling at Q0.8, one RNE, zero-order pad=128.

    src[y][x] is an S8 plane. Pixel centres at (i+0.5)*scale - 0.5 + origin.
    Coordinates are integer Q8; the fractional part is used for the weights and
    the result is rounded once with RNE before clamping/padding.
    """
    out = []
    for oy in range(dh):
        row = []
        for ox in range(dw):
            # half-pixel source coordinate in Q8
            cx = (2 * ox + 1) * scale_x_q8 - 256 + 2 * origin_x_q8
            cy = (2 * oy + 1) * scale_y_q8 - 256 + 2 * origin_y_q8
            if cx < 0 or cy < 0:
                row.append(pad)
                continue
            ix = cx >> 9          # /512 = half of the Q8 coordinate
            iy = cy >> 9
            fx = cx & 511
            fy = cy & 511
            if ix >= sw - 1 and fx:
                ix, fx = sw - 1, 0
            if iy >= sh - 1 and fy:
                iy, fy = sh - 1, 0
            if ix < 0 or iy < 0 or ix >= sw or iy >= sh:
                row.append(pad)
                continue
            x1 = min(ix + 1, sw - 1)
            y1 = min(iy + 1, sh - 1)
            p00 = src[iy][ix]
            p10 = src[iy][x1]
            p01 = src[y1][ix]
            p11 = src[y1][x1]
            # weights Q9 x Q9 -> Q18; the sum of the four weights is 1<<18
            w00 = (512 - fx) * (512 - fy)
            w10 = fx * (512 - fy)
            w01 = (512 - fx) * fy
            w11 = fx * fy
            acc = p00 * w00 + p10 * w10 + p01 * w01 + p11 * w11
            row.append(rne_shift(acc, 18))
        out.append(row)
    return out


def nearest_center(src, sw, sh, dw, dh, pad=128):
    """Nearest at the centre of the destination pixel (Q16.16 style mapping)."""
    out = []
    for oy in range(dh):
        sy = ((2 * oy + 1) * sh) // (2 * dh)
        row = []
        for ox in range(dw):
            sx = ((2 * ox + 1) * sw) // (2 * dw)
            if sx < 0 or sy < 0 or sx >= sw or sy >= sh:
                row.append(pad)
            else:
                row.append(src[sy][sx])
        out.append(row)
    return out


def homography_q16_16(x, y, h):
    """Apply an 8-coefficient Q16.16 homography (h[8] is the fixed 1.0)."""
    h0, h1, h2, h3, h4, h5, h6, h7 = h
    den = h6 * x + h7 * y + (1 << 16)
    if den == 0:
        return None
    # x,y are integer pixel coordinates; all h are Q16.16, so the quotient
    # of the two Q16.16 values is already an integer pixel coordinate.
    xn = h0 * x + h1 * y + h2
    yn = h3 * x + h4 * y + h5
    # round to nearest on the magnitude, then integer division
    def div_rne(a, b):
        neg = (a < 0) != (b < 0)
        a, b = abs(a), abs(b)
        q, r = divmod(a, b)
        if 2 * r >= b:
            q += 1
        return -q if neg else q
    return div_rne(xn, den), div_rne(yn, den)


def selftest():
    # RGB565 bit replication
    check(rgb565_to_rgb888(0x0000) == (0, 0, 0), "rgb565 black")
    check(rgb565_to_rgb888(0xFFFF) == (255, 255, 255), "rgb565 white")
    check(rgb565_to_rgb888(0xF800) == (255, 0, 0), "rgb565 red")
    check(rgb565_to_rgb888(0x07E0) == (0, 255, 0), "rgb565 green")
    check(rgb565_to_rgb888(0x001F) == (0, 0, 255), "rgb565 blue")
    # OCR gray
    check(gray_ocr(0, 0, 0) == 0, "gray black")
    check(gray_ocr(255, 255, 255) == 255, "gray white")
    check(gray_ocr(255, 0, 0) == (77 * 255 + 128) >> 8, "gray red")
    check(gray_ocr(0, 255, 0) == (150 * 255 + 128) >> 8, "gray green")
    check(gray_ocr(0, 0, 255) == (29 * 255 + 128) >> 8, "gray blue")
    # RNE boundaries
    check(rne_shift(4, 1) == 2, "rne 4>>1")
    check(rne_shift(5, 1) == 2, "rne 5>>1 tie even")
    check(rne_shift(7, 1) == 4, "rne 7>>1 tie odd")
    check(rne_shift(-5, 1) == -2, "rne -5>>1 magnitude")
    check(rne_shift(3, 0) == 3, "rne shift 0")
    # nearest centre mapping: 4 -> 2 picks the centre samples
    src = [[0, 1, 2, 3],
           [4, 5, 6, 7],
           [8, 9, 10, 11],
           [12, 13, 14, 15]]
    nn = nearest_center(src, 4, 4, 2, 2)
    check(nn == [[5, 7], [13, 15]], "nearest centre 4->2")
    # bilinear 2x2 -> 2x2 with scale 1.0 in Q8 (256): identity at centres
    b = bilinear_half_pixel_q8(src, 4, 4, 2, 2, 512, 512)
    check(b == [[2, 4], [10, 12]], "bilinear 4->2 scale 2 Q8 centres")
    # pad outside the source
    b2 = bilinear_half_pixel_q8(src, 4, 4, 2, 2, 512, 512, -1024, -1024)
    check(b2[0][0] == 128, "bilinear pad outside")
    # homography identity and translation
    ident = (1 << 16, 0, 0, 0, 1 << 16, 0, 0, 0)
    check(homography_q16_16(10, 20, ident) == (10, 20), "homography identity")
    trans = (1 << 16, 0, 3 << 16, 0, 1 << 16, -2 << 16, 0, 0)
    check(homography_q16_16(10, 20, trans) == (13, 18), "homography translation")
    check(homography_q16_16(0, 0, (0, 0, 0, 0, 0, 0, 0, 0)) == (0, 0),
          "homography identity default")

    if ERRORS == 0:
        print("PREPROC: PASS checks=%d errors=0" % CHECKS)
        return 0
    print("PREPROC: FAIL checks=%d errors=%d" % (CHECKS, ERRORS))
    return 1


if __name__ == "__main__":
    sys.exit(selftest())
