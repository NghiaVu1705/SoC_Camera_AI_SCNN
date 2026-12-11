#!/usr/bin/env python3
"""p10_engine_golden.py - Full 4-model bit-exact golden generator & checker for eits_engine_top_full.

Covers P9-02a (helmet 13 nodes), P9-02b (plate 12 + ocr 12), P9-02c (coarse 47 x cold/warm),
P9-03 / VI-08a..c / VI-09:
  - Compares every byte of every intermediate/output S8/S1 tensor at node_done against $EITS_GOLDEN
  - Parses & CRC-checks every output-ring HEAD v2 record (32B header + S32 payload), reassembles tiles,
    and compares every S32 element against $EITS_GOLDEN
  - On any mismatch, invokes golden_io.first_mismatch + graph_ref diagnostics to report (node, c, y, x)

Exit codes: 0 PASS, 1 FAIL, 2 usage, 3 BLOCKED (golden missing).
"""
import argparse
import json
import os
import struct
import subprocess
import sys
import zlib

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
VER = os.path.dirname(HERE)
FPGA = os.path.dirname(VER)
ORACLE = os.path.join(VER, "oracle")
ANALYSIS = os.path.join(VER, "analysis")
sys.path.insert(0, ORACLE)
sys.path.insert(0, ANALYSIS)

import numpy as np
import golden_io as gio
import p10_lif_ref as lref

NODE_COUNT = 84
MODEL_IDS = {"coarse": 0, "helmet": 1, "plate": 2, "ocr": 3}

# 9 full-model golden runs covering >= 2 cases/model plus coarse warm_frame1
JOBS = [
    {"model": "helmet", "case": "case00",      "frame_id": 0, "reset_mode": 0}, # cold power-on
    {"model": "helmet", "case": "case01",      "frame_id": 1, "reset_mode": 1}, # soft_reset
    {"model": "plate",  "case": "case00",      "frame_id": 0, "reset_mode": 1},
    {"model": "plate",  "case": "case01",      "frame_id": 1, "reset_mode": 1},
    {"model": "ocr",    "case": "case00",      "frame_id": 0, "reset_mode": 1},
    {"model": "ocr",    "case": "case01",      "frame_id": 1, "reset_mode": 1},
    {"model": "coarse", "case": "case00",      "frame_id": 0, "reset_mode": 1}, # cold frame 0
    {"model": "coarse", "case": "warm_frame1", "frame_id": 1, "reset_mode": 0}, # WARM frame 1 (no reset!)
    {"model": "coarse", "case": "case01",      "frame_id": 0, "reset_mode": 1}, # soft_reset -> cold
]


def bytes_to_hex256_lines(data):
    rem = len(data) % 32
    if rem:
        data = data + b"\x00" * (32 - rem)
    return [data[i:i + 32][::-1].hex() for i in range(0, len(data), 32)]


def read_hex256_file(path, nbytes):
    beats = []
    with open(path, "r", encoding="ascii") as fh:
        for line in fh:
            s = line.strip()
            if s:
                beats.append(bytes.fromhex(s)[::-1])
    raw = b"".join(beats)
    return raw[:nbytes]


def cmd_gen(out_dir):
    try:
        g = gio.Golden()
    except gio.GoldenBlocked as exc:
        print("P10_ENGINE_GOLDEN: BLOCKED:", exc)
        return 3

    prog_dir = os.path.join(out_dir, "prog")
    vec_dir = os.path.join(out_dir, "vec")
    os.makedirs(prog_dir, exist_ok=True)
    os.makedirs(vec_dir, exist_ok=True)

    bundle_path = os.path.join(prog_dir, "program.bundle")
    map_path = os.path.join(prog_dir, "program.map.json")
    rec_path = os.path.join(prog_dir, "records.bin")

    gen_prog = os.path.join(FPGA, "firmware", "target", "ae350_smoke", "tools", "gen_p10_program.py")
    gen_rec = os.path.join(FPGA, "src", "rtl_p10", "tools", "gen_p10_records.py")

    subprocess.check_call([
        sys.executable, "-B", gen_prog,
        "--repo-root", FPGA, "--out", bundle_path, "--map", map_path, "--hex-dir", vec_dir
    ])
    subprocess.check_call([
        sys.executable, "-B", gen_rec,
        "--repo-root", FPGA, "--program-bundle", bundle_path, "--out", rec_path, "--hex-dir", vec_dir
    ])

    pmap = json.load(open(map_path, "r", encoding="utf-8"))
    models_by_name = {m["name"]: m for m in pmap["models"]}
    nodes = pmap["nodes"]
    assert len(nodes) == NODE_COUNT

    # Node metadata table: 4 words per node [dst_page, tensor_bytes (packed 7680 for LIF), op, is_head]
    node_words = []
    for n in nodes:
        tbytes = 7680 if n["op"] == 2 else int(n["tensor_bytes"])
        node_words.extend([int(n["dst_page"]), tbytes, int(n["op"]), 1 if n["op"] == 6 else 0])
    with open(os.path.join(vec_dir, "node_info.hex"), "w") as fh:
        for w in node_words:
            fh.write("%08x\n" % (w & 0xFFFFFFFF))

    # Concatenate all case inputs + emit job_cfg.hex
    in_lines = []
    job_words = [len(JOBS)]
    in_off = 0
    for ji, jb in enumerate(JOBS):
        mname = jb["model"]
        cname = jb["case"]
        minfo = models_by_name[mname]
        in_case = "case01" if (mname == "coarse" and cname == "warm_frame1") else cname
        raw_in = g.input(mname, in_case).data
        lines = bytes_to_hex256_lines(raw_in)
        in_lines.extend(lines)
        job_words.extend([
            MODEL_IDS[mname],
            int(minfo["start_node"]),
            int(jb["frame_id"]),
            int(minfo["wrow_base"]),
            int(minfo["wparam_base"]),
            int(jb["reset_mode"]),
            len(lines),
            in_off,
        ])
        in_off += len(lines)

    with open(os.path.join(vec_dir, "all_inputs.hex256"), "w") as fh:
        fh.write("\n".join(in_lines) + "\n")
    with open(os.path.join(vec_dir, "job_cfg.hex"), "w") as fh:
        for w in job_words:
            fh.write("%08x\n" % (w & 0xFFFFFFFF))

    print("P10_ENGINE_GOLDEN: generated vectors for %d jobs (%d total input beats) in %s" %
          (len(JOBS), in_off, vec_dir))
    return 0


def reassemble_head_records(ring_log_path, expected_head_shapes):
    """Replay OUT_RING writes + ack records to reconstruct each HEAD node's S32 [C, H, W] array."""
    ring = bytearray(1 << 20)
    mask = (1 << 20) - 1
    out_arrays = {}
    records_by_node = {}

    with open(ring_log_path, "r", encoding="ascii") as fh:
        for line in fh:
            parts = line.strip().split()
            if not parts:
                continue
            if parts[0] == "W":
                addr = int(parts[1], 16)
                beat = bytes.fromhex(parts[2])[::-1]
                off = (addr - 0x10300000) & mask
                ring[off:off + 32] = beat
            elif parts[0] == "A":
                rd_ptr = int(parts[1], 16)
                wr_ptr = int(parts[2], 16)
                used = wr_ptr - rd_ptr
                if used < 32:
                    raise AssertionError("head commit with used=%d < 32" % used)
                # Gather wrapped record bytes
                rec = bytearray(used)
                for k in range(used):
                    rec[k] = ring[(rd_ptr + k) & mask]
                hdr = bytes(rec[:32])
                payload = bytes(rec[32:])
                magic, ver, model, dtype, flags, frame_id, nid, grp, C, H, W, blen, ty, tx, crc_got = (
                    struct.unpack("<IBBBBI BBHHH I HH I", hdr)
                )
                if magic != 0x45484452 or ver != 2 or dtype != 1:
                    raise AssertionError("bad v2 head header magic=0x%08x ver=%d dtype=%d" % (magic, ver, dtype))
                crc_exp = zlib.crc32(payload) & 0xFFFFFFFF
                if crc_got != crc_exp:
                    raise AssertionError("CRC mismatch on node=%d grp=%d ty=%d tx=%d: got=0x%08x exp=0x%08x" %
                                         (nid, grp, ty, tx, crc_got, crc_exp))
                live = min(12, C - 12 * grp)
                assert blen % (live * 4) == 0
                npix = blen // (live * 4)
                tw = min(16, W - tx)
                assert npix % tw == 0
                th = npix // tw
                if nid not in out_arrays:
                    out_arrays[nid] = np.zeros((C, H, W), dtype=np.int32)
                    records_by_node[nid] = 0
                records_by_node[nid] += 1
                tile_vals = np.frombuffer(payload[:blen], dtype="<i4").reshape(th, tw, live)
                # [th, tw, live] -> [live, th, tw]
                out_arrays[nid][12 * grp:12 * grp + live, ty:ty + th, tx:tx + tw] = tile_vals.transpose(2, 0, 1)
    return out_arrays, records_by_node


def cmd_verify(out_dir):
    try:
        g = gio.Golden()
    except gio.GoldenBlocked as exc:
        print("P10_ENGINE_GOLDEN: BLOCKED:", exc)
        return 3

    pmap = json.load(open(os.path.join(out_dir, "prog", "program.map.json"), "r", encoding="utf-8"))
    models_by_name = {m["name"]: m for m in pmap["models"]}
    nodes = pmap["nodes"]
    dump_dir = os.path.join(out_dir, "dump")

    total_nodes_checked = 0
    total_bytes_checked = 0
    errors = 0

    for ji, jb in enumerate(JOBS):
        mname = jb["model"]
        cname = jb["case"]
        minfo = models_by_name[mname]
        first_gid = int(minfo["start_node"])
        ncnt = int(minfo["node_count"])

        # Reassemble HEAD records if any HEAD node exists in this model
        ring_path = os.path.join(dump_dir, "job_%0d_ring.txt" % ji)
        head_arrays, head_rec_cnt = ({}, {})
        if os.path.isfile(ring_path):
            head_arrays, head_rec_cnt = reassemble_head_records(ring_path, {})

        job_ok = True
        for local_i in range(ncnt):
            gid = first_gid + local_i
            ninfo = nodes[gid]
            op = int(ninfo["op"])
            exp_t = g.node_output(mname, cname, local_i)

            if op == 6:  # HEAD -> S32 reassembled from ring
                if gid not in head_arrays:
                    print("FAIL job %d (%s/%s) node %d (%s): missing HEAD ring records" %
                          (ji, mname, cname, gid, ninfo["name"]))
                    errors += 1
                    job_ok = False
                    continue
                got_arr = head_arrays[gid]
                got_bytes = got_arr.astype("<i4").tobytes()
                mm = gio.first_mismatch(got_bytes, exp_t.data, exp_t.shape, exp_t.dtype)
                if mm is not None:
                    print("FAIL job %d (%s/%s) HEAD node %d (%s): %s" %
                          (ji, mname, cname, gid, ninfo["name"], gio.format_mismatch("head", mm)))
                    errors += 1
                    job_ok = False
                else:
                    total_bytes_checked += len(got_bytes)
                    total_nodes_checked += 1
            elif op == 2:  # LIF -> 7,680 B packed S1 in DDR
                dpath = os.path.join(dump_dir, "job_%0d_node_%0d.hex256" % (ji, gid))
                got_bytes = read_hex256_file(dpath, 7680)
                exp_s1 = lref.pack_s1_chw(np.frombuffer(exp_t.data, dtype=np.uint8))
                if got_bytes != exp_s1:
                    for b in range(7680):
                        if got_bytes[b] != exp_s1[b]:
                            print("FAIL job %d (%s/%s) LIF node %d (%s): packed S1 byte %d got=0x%02x exp=0x%02x" %
                                  (ji, mname, cname, gid, ninfo["name"], b, got_bytes[b], exp_s1[b]))
                            break
                    errors += 1
                    job_ok = False
                else:
                    total_bytes_checked += 7680
                    total_nodes_checked += 1
            else:  # S8 CHW tensor in DDR
                nbytes = int(ninfo["tensor_bytes"])
                dpath = os.path.join(dump_dir, "job_%0d_node_%0d.hex256" % (ji, gid))
                got_bytes = read_hex256_file(dpath, nbytes)
                mm = gio.first_mismatch(got_bytes, exp_t.data, exp_t.shape, exp_t.dtype)
                if mm is not None:
                    print("FAIL job %d (%s/%s) node %d (%s, op=%d): %s" %
                          (ji, mname, cname, gid, ninfo["name"], op, gio.format_mismatch("ddr", mm)))
                    errors += 1
                    job_ok = False
                    break  # stop at first mismatching node inside the job
                else:
                    total_bytes_checked += nbytes
                    total_nodes_checked += 1

        if job_ok:
            print("P10_ENGINE_GOLDEN: job[%d] %s/%s (%d nodes) BIT-EXACT PASS" %
                  (ji, mname, cname, ncnt))

    if errors == 0:
        print("P10_ENGINE_GOLDEN: PASS jobs=%d nodes=%d bytes=%d errors=0" %
              (len(JOBS), total_nodes_checked, total_bytes_checked))
        return 0
    print("P10_ENGINE_GOLDEN: FAIL nodes=%d errors=%d" % (total_nodes_checked, errors))
    return 1


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    for name in ("gen", "verify"):
        p = sub.add_parser(name)
        p.add_argument("--out", required=True)
    args = ap.parse_args()
    if args.cmd == "gen":
        return cmd_gen(args.out)
    return cmd_verify(args.out)


if __name__ == "__main__":
    sys.exit(main())
