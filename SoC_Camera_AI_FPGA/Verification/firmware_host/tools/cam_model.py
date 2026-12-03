#!/usr/bin/env python3
"""cam_model.py - independent Python model of everything the V1 camera test prints.

Nothing here shares code with src/eits_cam.c or tests/mock_hw.c: the synthetic scene, the
RGB565 -> gray formula, the statistics, the ASCII preview, the filter bank (re-derived from
formulas, not copied from the C table) and the expected engine outputs (project oracle
requant_s8 + exact integer accumulate) are written again from the written definitions
(CAM_CSR_V1.md, README.md, the comment block of src/eits_cam.c).

Used by tools/check_cam.py (unit level) and tools/run_mock_tests.py (whole firmware flow
against the mock: CAP_SUM, gray statistics, ASCII rows, PGM bytes, CAM-OUT values).
"""
import sys
sys.dont_write_bytecode = True

W, H = 160, 90
N_PIX = W * H
ART_W, ART_H = 40, 22
RAMP = " .:-=+*#%@"
WIN_X0, WIN_Y0, WIN_W, N_WIN = 64, 43, 4, 8
S8_OFFSET = 128


def pat(x, y):
    """Synthetic scene of the mock camera: stored pixel (x, y) -> RGB565 word."""
    r = (x * 31 + 79) // 159
    g = (y * 63 + 44) // 89
    b = ((x + y) * 31 + 124) // 248
    dx, dy = x - 100, y - 40
    d2 = dx * dx + dy * dy
    if d2 < 400:                                  # bright disc
        r, g, b = 31, 63, 31 - d2 // 20
    elif 56 <= x < 96 and 38 <= y < 52:           # texture patch
        v = (x * 5 + y * y * 3) & 15
        r, g, b = (v * 2) & 31, (v * 4) & 63, ((15 - v) * 2) & 31
    elif y >= 70 and (x // 10) % 2 == 0:          # dark bars
        r, g, b = r // 8, g // 8, b // 8
    return (r << 11) | (g << 5) | b


def gray565(px):
    """8-bit gray of an RGB565 word: expand to 8 bits per channel, BT.601 integers (sum 256), rounded."""
    r5, g6, b5 = (px >> 11) & 31, (px >> 5) & 63, px & 31
    r = (r5 << 3) | (r5 >> 2)
    g = (g6 << 2) | (g6 >> 4)
    b = (b5 << 3) | (b5 >> 2)
    return (77 * r + 150 * g + 29 * b + 128) >> 8


def words():
    return [pat(x, y) for y in range(H) for x in range(W)]


def cap_sum(ws=None):
    return sum(words() if ws is None else ws) & 0xFFFFFFFF


def gray_image(ws=None):
    return [gray565(v) for v in (words() if ws is None else ws)]


def stats(g):
    n = len(g)
    return min(g), max(g), (sum(g) + n // 2) // n


def ramp_char(v):
    return RAMP[(v * 10) >> 8]


def ascii_rows(g):
    """40x22 preview: cell = rounded mean of x in [4cx, 4cx+4), y in [90*cy//22, 90*(cy+1)//22)."""
    rows = []
    for cy in range(ART_H):
        y0, y1 = cy * H // ART_H, (cy + 1) * H // ART_H
        line = ""
        for cx in range(ART_W):
            vals = [g[y * W + x] for y in range(y0, y1) for x in range(cx * 4, cx * 4 + 4)]
            line += ramp_char((sum(vals) + len(vals) // 2) // len(vals))
        rows.append(line)
    return rows


def pgm_bytes(g):
    return b"P5\n160 90\n255\n" + bytes(g)


# ---- filter bank, derived from formulas (name, 16 weights row-major, bias, M, SH) ----

def _k(f, scale):
    return [f(r, c) * scale for r in range(4) for c in range(4)]


_RW = [1, 2, 2, 1]
_CW = [-1, -1, 1, 1]
_RIDGE = [-1, 1, 1, -1]
_LAP = [[0, -1, -1, 0], [-1, 2, 2, -1], [-1, 2, 2, -1], [0, -1, -1, 0]]

FILTERS = [
    ("sobel_x",         _k(lambda r, c: _RW[r] * _CW[c], 32), 0, 1, 8),
    ("sobel_y",         _k(lambda r, c: _CW[r] * _RW[c], 32), 0, 1, 8),
    ("laplacian",       _k(lambda r, c: _LAP[r][c], 32), 0, 5, 10),
    ("box_blur",        _k(lambda r, c: 1, 64), 0, 1, 10),
    ("diag_45",         _k(lambda r, c: r - c, 21), 0, 3, 9),
    ("diag_135",        _k(lambda r, c: r + c - 3, 21), 0, 3, 9),
    ("prewitt_x",       _k(lambda r, c: _CW[c], 64), 0, 5, 11),
    ("prewitt_y",       _k(lambda r, c: _CW[r], 64), 0, 5, 11),
    ("center_surround", _k(lambda r, c: 3 if (r in (1, 2) and c in (1, 2)) else -1, 21), 0, 5, 10),
    ("gauss_blur",      _k(lambda r, c: _RW[r] * _RW[c], 16), 0, 57, 15),
    ("ridge_h",         _k(lambda r, c: _RIDGE[r], 64), 0, 5, 11),
    ("ridge_v",         _k(lambda r, c: _RIDGE[c], 64), 0, 5, 11),
]


def windows(g):
    """8 adjacent 4x4 windows of the centre strip, row-major, S8 = gray - 128."""
    out = []
    for i in range(N_WIN):
        x0 = WIN_X0 + WIN_W * i
        out.append([g[(WIN_Y0 + r) * W + x0 + c] - S8_OFFSET for r in range(4) for c in range(4)])
    return out


def engine_expected(oracle, g):
    """-> [pixel][filter] RQ8 (project oracle requant_s8), plus the exact accumulators."""
    res, accs = [], []
    for win in windows(g):
        row, arow = [], []
        for name, w, bias, m, sh in FILTERS:
            acc = bias + sum(a * b for a, b in zip(w, win))
            row.append(oracle(acc, m, sh, relu=False))
            arow.append(acc)
        res.append(row)
        accs.append(arow)
    return res, accs
