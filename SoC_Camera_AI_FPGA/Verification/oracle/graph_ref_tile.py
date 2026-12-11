#!/usr/bin/env python3
"""graph_ref_tile.py - tile grid, command order and (tile, group) slicing of the graph oracle.

Contract (Spec R-EX-04 / R-EX-05, RTL Plan P12-05, ICD App. D.8):
  * one command = one output tile (<= 8x16 pixels, raster inside the tile) x one group of 12
    output channels (lanes 0..11 = channels 12g..12g+11, lanes beyond C are 0);
  * the tile grid is the raster 8x16 over the output plane (tile rows outer, tile columns
    inner), the last tiles are cut by H / W; STEM tiles are always exactly 8x16; the OCR
    profile uses 1x16 tiles with one odd 1x8 tile (ocr_edge8) when W % 16 == 8;
  * the engine schedules tile-outer, group-inner so a DENSE/STEM/OCR source patch is loaded
    once for all groups of the tile (RTL Plan P12-05); the static command vectors of
    gen_p10_records.py (cmds_*.hex) are group-major.  Both orders are available.
  * a 12-lane word of the canonical out_write_record carries each lane as (value & 0xFFFFFFFF)
    (S8 results sign-extended to 32 bit), lane 0 in the least significant bits.

Only numpy and the standard library; no package data is read here.
"""
import collections
import sys

sys.dont_write_bytecode = True

try:
    import numpy as np
except ImportError:                                     # pragma: no cover
    np = None

LANES = 12
TILE_H = 8
TILE_W = 16
ORDERS = ("tile_outer", "group_outer")

Tile = collections.namedtuple("Tile", "ty tx th tw edge8")
Command = collections.namedtuple("Command", "node g ti tile lanes mask seq")
Location = collections.namedtuple("Location", "ti tile g lane pixel py px")


def tile_grid(kind, h, w):
    """Tiles (ty, tx, th, tw, edge8) of an output plane h x w of an engine profile kind
    ('STEM', 'DW', 'DENSE', 'DENSE_S1', 'OCR')."""
    th_max = 1 if kind == "OCR" else TILE_H
    if kind == "OCR" and h != 1:
        raise ValueError("OCR node with H=%d" % h)
    tiles = []
    for ty in range(0, h, th_max):
        for tx in range(0, w, TILE_W):
            th = min(th_max, h - ty)
            tw = min(TILE_W, w - tx)
            if kind == "STEM" and (th, tw) != (TILE_H, TILE_W):
                raise ValueError("STEM tile %dx%d is not 8x16 (plane %dx%d)" % (th, tw, h, w))
            if kind == "OCR" and tw not in (8, 16):
                raise ValueError("OCR tile width %d is neither 16 nor 8" % tw)
            tiles.append(Tile(ty, tx, th, tw, kind == "OCR" and tw == 8))
    return tiles


def group_count(channels):
    """Number of 12-lane output groups of a tensor with `channels` channels."""
    return (channels + LANES - 1) // LANES


def group_lanes(channels, g):
    """Live lanes of group g (12 except for the last, partial group)."""
    return max(0, min(LANES, channels - LANES * g))


def lane_mask(channels, g):
    """Prefix lane mask of group g (0xFFF for a full group)."""
    return (1 << group_lanes(channels, g)) - 1


def tile_pixels(tile):
    return tile.th * tile.tw


def iter_commands(node, tiles, order="tile_outer"):
    """Commands (tile x group) of a conv-like node in the requested order:
    'tile_outer' (tile rows/columns outer, group inner: the engine schedule) or 'group_outer'
    (group outer, tile raster inner: the cmds_*.hex vectors of gen_p10_records.py)."""
    if order not in ORDERS:
        raise ValueError("order must be one of %r" % (ORDERS,))
    channels = node.out_shape[0]
    ngroups = group_count(channels)
    seq = 0
    if order == "tile_outer":
        pairs = ((ti, g) for ti in range(len(tiles)) for g in range(ngroups))
    else:
        pairs = ((ti, g) for g in range(ngroups) for ti in range(len(tiles)))
    for ti, g in pairs:
        yield Command(node, g, ti, tiles[ti], group_lanes(channels, g), lane_mask(channels, g), seq)
        seq += 1


def reload_flags(kind, cmds):
    """Per command of a sequence: True when a new source patch has to be loaded before it (R-EX-05):
    DW reloads for every command (the patch holds the 12 channels of one group), DENSE / DENSE_S1 /
    STEM / OCR load once per tile and serve every group of that tile (consecutive commands of the
    same tile need no reload)."""
    flags = []
    prev = None
    for cmd in cmds:
        flags.append(kind == "DW" or cmd.ti != prev)
        prev = cmd.ti
    return flags


def locate(shape, tiles, kind, c, y, x):
    """Command coordinates of the element (c, y, x) of a conv-like tensor of `shape` (C,H,W):
    tile index and tile, group, lane (= c % 12), pixel index inside the tile (raster)."""
    cc, h, w = shape
    if not (0 <= c < cc and 0 <= y < h and 0 <= x < w):
        raise IndexError("(c=%d y=%d x=%d) outside shape %r" % (c, y, x, tuple(shape)))
    th_max = 1 if kind == "OCR" else TILE_H
    ntx = (w + TILE_W - 1) // TILE_W
    ti = (y // th_max) * ntx + x // TILE_W
    tile = tiles[ti]
    py, px = y - tile.ty, x - tile.tx
    return Location(ti, tile, c // LANES, c % LANES, py * tile.tw + px, py, px)


# -------------------------------------------------------------------- slicing / scattering
def slice_lanes(t, g, tile):
    """Expected content of one command: int64 array (pixels, 12) of tensor t [C,H,W] for group g
    and tile; pixels in raster order inside the tile, lanes beyond C are 0."""
    c = t.shape[0]
    n = group_lanes(c, g)
    c0 = LANES * g
    out = np.zeros((tile.th * tile.tw, LANES), dtype=np.int64)
    if n:
        sub = np.asarray(t[c0:c0 + n, tile.ty:tile.ty + tile.th, tile.tx:tile.tx + tile.tw])
        out[:, :n] = sub.reshape(n, -1).T
    return out


def scatter_lanes(dst, g, tile, lanes):
    """Inverse of slice_lanes: write the live lanes of a (pixels, 12) array into dst [C,H,W];
    returns the number of elements written.  Dead lanes must be 0 (checked)."""
    c = dst.shape[0]
    n = group_lanes(c, g)
    c0 = LANES * g
    lanes = np.asarray(lanes)
    if lanes.shape != (tile.th * tile.tw, LANES):
        raise ValueError("lanes %r for a %dx%d tile" % (lanes.shape, tile.th, tile.tw))
    if n < LANES and np.any(lanes[:, n:]):
        raise ValueError("non-zero dead lanes in group %d" % g)
    if n:
        dst[c0:c0 + n, tile.ty:tile.ty + tile.th, tile.tx:tile.tx + tile.tw] = \
            lanes[:, :n].T.reshape(n, tile.th, tile.tw)
    return n * tile.th * tile.tw


def pack_words384(lanes):
    """Canonical out_write_record words (384 bit): one python int per pixel, lane l in bits
    [32l+31:32l] as (value & 0xFFFFFFFF), lane 0 least significant."""
    words = []
    for row in np.asarray(lanes).tolist():
        v = 0
        for lane, val in enumerate(row):
            v |= (int(val) & 0xFFFFFFFF) << (32 * lane)
        words.append(v)
    return words


def unpack_words384(words):
    """Inverse of pack_words384: int64 (pixels, 12) with each lane sign-extended from 32 bit."""
    out = np.zeros((len(words), LANES), dtype=np.int64)
    for p, v in enumerate(words):
        for lane in range(LANES):
            x = (v >> (32 * lane)) & 0xFFFFFFFF
            out[p, lane] = x - (1 << 32) if x & 0x80000000 else x
    return out


def vector_view(t, order="group_outer"):
    """12-lane vector view of a whole tensor t [C,H,W] (the unit of ADD / LIF / UP2X / MEAN
    nodes): int64 (nvec, 12), lanes beyond C are 0.  order 'group_outer': vector index =
    g*H*W + y*W + x (e.g. LIF 64x24x40: 6 x 960 = 5760); 'pixel_outer': (y*W + x)*G + g."""
    t = np.asarray(t)
    c, h, w = t.shape
    g = group_count(c)
    pad = np.zeros((g * LANES, h * w), dtype=np.int64)
    pad[:c] = t.reshape(c, -1)
    v = pad.reshape(g, LANES, h * w).transpose(0, 2, 1)              # (g, pixel, lane)
    if order == "group_outer":
        return np.ascontiguousarray(v).reshape(g * h * w, LANES)
    if order == "pixel_outer":
        return np.ascontiguousarray(v.transpose(1, 0, 2)).reshape(h * w * g, LANES)
    raise ValueError("vector order must be 'group_outer' or 'pixel_outer'")


def head_payload(lanes_s32, nlanes):
    """Head record v2 payload (Spec D.8) of one command: pixels in raster order inside the tile,
    in each pixel lanes 0..nlanes-1, every element a little-endian S32; byte_len = pixels * nlanes * 4."""
    a = np.asarray(lanes_s32)[:, :nlanes].astype("<i4")
    return a.tobytes()


def reassemble_head(shape, records):
    """Firmware side of head record v2 (Spec D.8, CR-P0-09): rebuild the S32 head tensor [C,H,W] from
    records (g, tile_y, tile_x, payload bytes) using only what a record carries: the tensor C/H/W,
    group g, tile origin and byte_len (tile width tw = min(16, W - tile_x), pixels = byte_len /
    (4*lanes), th = pixels / tw, lanes = min(12, C - 12g)); element p of lane l belongs to channel
    12g+l, row tile_y + p // tw, column tile_x + p % tw.  Returns (tensor int32, problems) where
    problems lists a wrong byte_len, a pixel count that is not a multiple of tw, writes outside the
    plane, an element written twice, an element never written and a wrong total (4*C*H*W)."""
    c, h, w = shape
    out = np.zeros(shape, dtype=np.int32)
    seen = np.zeros(shape, dtype=np.int16)
    problems = []
    total = 0
    for g, ty, tx, payload in records:
        lanes = min(LANES, c - LANES * g)
        tw = min(TILE_W, w - tx)
        n = len(payload)
        total += n
        if lanes <= 0 or tw <= 0 or n == 0 or n % (4 * lanes):
            problems.append("record g=%d tile=(%d,%d): byte_len %d is not a multiple of 4*lanes(%d)" % (g, ty, tx, n, lanes))
            continue
        pixels = n // (4 * lanes)
        if pixels % tw:
            problems.append("record g=%d tile=(%d,%d): %d pixels is not a multiple of tw=%d" % (g, ty, tx, pixels, tw))
            continue
        ys = ty + np.arange(pixels) // tw
        xs = tx + np.arange(pixels) % tw
        if ys.max() >= h:
            problems.append("record g=%d tile=(%d,%d): rows %d.. outside the plane (H=%d)" % (g, ty, tx, int(ys.max()), h))
            continue
        a = np.frombuffer(payload, dtype="<i4").reshape(pixels, lanes)
        ch = (LANES * g + np.arange(lanes))[:, None]
        out[ch, ys[None, :], xs[None, :]] = a.T
        seen[ch, ys[None, :], xs[None, :]] += 1
    if total != 4 * c * h * w:
        problems.append("sum of byte_len %d != 4*C*H*W = %d" % (total, 4 * c * h * w))
    if np.any(seen > 1):
        problems.append("%d elements written more than once" % int(np.count_nonzero(seen > 1)))
    if np.any(seen == 0):
        problems.append("%d elements never written" % int(np.count_nonzero(seen == 0)))
    return out, problems


# ------------------------------------------------------------------- source patch geometry
def patch_geometry(tile, kh, kw, sh, sw, pt, pl):
    """(row0, col0, patch_h, patch_w) of the source patch of a tile: origin (ty*sh - pad_top,
    tx*sw - pad_left), size ((th-1)*sh + kh) x ((tw-1)*sw + kw); parts outside the plane are zero."""
    return (tile.ty * sh - pt, tile.tx * sw - pl,
            (tile.th - 1) * sh + kh, (tile.tw - 1) * sw + kw)


def crop_patch(x, row0, col0, hp, wp):
    """Zero-padded crop of x [C,H,W]: rows row0..row0+hp-1, columns col0..col0+wp-1."""
    x = np.asarray(x)
    c, h, w = x.shape
    out = np.zeros((c, hp, wp), dtype=x.dtype)
    r0, r1 = max(row0, 0), min(row0 + hp, h)
    c0, c1 = max(col0, 0), min(col0 + wp, w)
    if r0 < r1 and c0 < c1:
        out[:, r0 - row0:r1 - row0, c0 - col0:c1 - col0] = x[:, r0:r1, c0:c1]
    return out
