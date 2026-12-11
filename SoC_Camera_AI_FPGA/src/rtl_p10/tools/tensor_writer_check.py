#!/usr/bin/env python3
"""tensor_writer_check.py - post-check of the head records written by the DUT (VM-13 / VM-17).

    tensor_writer_check.py --vecdir DIR --logdir DIR --case head_n039_coarse_vehicle_head [--case ...]

The testbench writes every record committed by eits_p10_head_writer (head beat + padded payload beats, 256-bit
hex lines in commit order) to <logdir>/<case>.ringlog.hex.  This tool parses that log with the independent code
of tensor_writer_lib.py (record layout of Spec D.8 v2, zlib CRC-32), checks every record (magic, version, dtype,
model/node/frame, group, C/H/W, byte_len = pixels*lanes*4, tile bounds, FIRST on the first and LAST on the last
record, CRC-32 over the padded payload), reassembles the CHW tensor exactly as the firmware must (element p of
lane l of group g -> c = 12g+l, y = tile_y + p div tw, x = tile_x + p mod tw; sum(byte_len) == 4*C*H*W, no
overlapping fragment) and compares it with the golden .s32 tensor (golden_io, SHA-256 checked).  The first
mismatch is reported as (node, c, y, x, got, exp).  Exit status 0 = all cases equal golden, 1 = FAIL,
3 = BLOCKED (golden data not available).
"""
import argparse
import os
import struct
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import tensor_writer_lib as L  # noqa: E402
import tensor_writer_gen as GEN  # noqa: E402


def parse_log(path):
    text = open(path).read()
    data = L.hex256_to_bytes(text)
    recs = []
    pos = 0
    while pos < len(data):
        head = data[pos:pos + 32]
        r = L.parse_record(head)
        padded = L.pad32(r["byte_len"])
        recs.append((r, data[pos + 32:pos + 32 + padded]))
        pos += 32 + padded
    assert pos == len(data), "log does not end on a record boundary"
    return recs


def check_case(vecdir, logdir, case, golden, nodes):
    cfg = [int(x, 16) for x in open(os.path.join(vecdir, case + ".cfg.hex")).read().split()]
    C, H, W = cfg[GEN.CFG_C], cfg[GEN.CFG_H], cfg[GEN.CFG_W]
    node, model, frame = cfg[GEN.CFG_NODE], cfg[GEN.CFG_MODEL], cfg[GEN.CFG_FRAME]
    recs = parse_log(os.path.join(logdir, case + ".ringlog.hex"))
    n = [x for x in nodes if x["gid"] == node][0]
    out = {}
    total = 0
    for k, (r, padded) in enumerate(recs):
        assert r["magic"] == L.MAGIC and r["version"] == 2 and r["dtype"] == 1, "record %d header" % k
        assert (r["model"], r["node"], r["frame_id"]) == (model, node, frame), "record %d model/node/frame" % k
        assert (r["C"], r["H"], r["W"]) == (C, H, W), "record %d C/H/W" % k
        assert L.crc32(padded) == r["crc32"], "record %d CRC-32" % k
        assert bytes(padded[r["byte_len"]:]) == bytes(len(padded) - r["byte_len"]), "record %d padding is not zero" % k
        assert bool(r["flags"] & L.FLAG_FIRST) == (k == 0), "record %d FIRST flag" % k
        assert bool(r["flags"] & L.FLAG_LAST) == (k == len(recs) - 1), "record %d LAST flag" % k
        assert r["flags"] & ~3 == 0, "record %d reserved flag bits" % k
        lanes = min(12, C - 12 * r["group"])
        tw = min(16, W - r["tile_x"])
        assert r["byte_len"] % (4 * lanes) == 0, "record %d byte_len" % k
        pixels = r["byte_len"] // (4 * lanes)
        assert pixels % tw == 0 and r["tile_y"] + pixels // tw <= H and r["tile_x"] + tw <= W, "record %d tile" % k
        total += r["byte_len"]
        for p in range(pixels):
            yy, x = divmod(p, tw)
            for l in range(lanes):
                key = (12 * r["group"] + l, r["tile_y"] + yy, r["tile_x"] + x)
                assert key not in out, "record %d overlaps an earlier fragment at %r" % (k, key)
                out[key] = struct.unpack_from("<i", padded, 4 * (p * lanes + l))[0]
    assert total == 4 * C * H * W, "sum(byte_len) = %d, expected %d" % (total, 4 * C * H * W)
    g, gio = golden
    t = g.node_output(n["model"], "case00", n["idx"])
    assert tuple(t.shape) == (C, H, W) and t.dtype == "<i4"
    flat = [out[(c, y, x)] for c in range(C) for y in range(H) for x in range(W)]
    mm = gio.first_mismatch(gio.flat_to_bytes(flat, "<i4"), t.data, t.shape, t.dtype)
    if mm is not None:
        raise AssertionError("reassembled head differs from golden: " + gio.format_mismatch("%d(%s)" % (node, n["name"]), mm))
    return len(recs), total


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--vecdir", required=True)
    ap.add_argument("--logdir", required=True)
    ap.add_argument("--case", action="append", required=True)
    ap.add_argument("--program-bundle")
    a = ap.parse_args()
    try:
        golden = GEN.open_golden()
    except GEN.Blocked as e:
        print("TW-CHECK: BLOCKED: %s" % e)
        return 3
    bundle = GEN.ensure_program_bundle(a.program_bundle, a.vecdir)
    nodes = GEN.load_program(bundle)
    rc = 0
    for c in a.case:
        try:
            nrec, nbytes = check_case(a.vecdir, a.logdir, c, golden, nodes)
            print("TW-CHECK: PASS %s: %d records, %d payload bytes, reassembled CHW equals golden" % (c, nrec, nbytes))
        except (AssertionError, OSError) as e:
            print("TW-CHECK: FAIL %s: %s" % (c, e))
            rc = 1
    return rc


if __name__ == "__main__":
    sys.exit(main())
