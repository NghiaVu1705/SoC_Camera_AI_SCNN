#!/usr/bin/env python3
"""weight_loader_vectors.py - stimulus and expected data of tb_eits_p10_weight_loader.

Compiles the P10 program bundle with gen_p10_program.py (the firmware tool, run as a
subprocess into <outdir>/prog), re-reads program.bundle and program.map.json with an
independent parser and writes the vector directory <outdir>/vec used through +VECDIR:

  wl_stage.hex256 weight stage image at 0x1020_0000, one 256-bit beat per line (lowest byte =
                 least significant), rebuilt here from the bundle sections and required to be
                 identical to the generator's own hex export (this is the DDR model content)
  wl_exp_rows.hex 2,040 lines of 1,536 bit: the rows192 slice of the bundle (section 2), row r at
                 absolute row r; bytes little-endian, i.e. the value rd_rsp_weights of the weight
                 bank must have after the loader copied the row
  wl_layers.hex  70 lines of 96 bit {pad16, pf_first16, ngrp16, node16, rows16, row0_16}: the conv-like
                 nodes in program order (row0 = absolute first row = WROW_BASE + weight_row_base)
  wl_pf_addr.hex 411 lines of 32 bit: byte address of every params_g12 group record
                 (0x1020_0000 + WPARAM_BASE + 16*param_base + 144*g)
  wl_exp_pf.hex  411 lines of 744 bit {shift[71:0], mult[287:0], bias[383:0]} (bias[i] = u32 word i,
                 mult[i] = word 12+i [23:0], shift[i] = word 24+i [5:0]) from section 3 of the bundle
  wl_meta.hex    eight 32-bit words: stage_beats, n_layers, n_groups, n_rows, n_weight_requests,
                 weight_requests_crossing_4KiB, param_requests_crossing_4KiB, groups_at_offset_16

The file names carry the prefix wl_ so that the directory can be merged with the vectors of the other
generators (the +VECDIR view of Verification/p10rtl).  Only the standard library is used; the package is only read, everything is written below
<outdir>, which must be outside the package.  Exit status 0 on success.

usage: weight_loader_vectors.py --repo-root <SoC_Camera_AI_FPGA> --out <outdir> [--prog-dir <dir>]
  --prog-dir  reuse an existing program.bundle/program.map.json/hex/stage.hex256 instead of running
              the generator
"""
import argparse
import hashlib
import json
import os
import struct
import subprocess
import sys

sys.dont_write_bytecode = True

STAGE_BASE = 0x10200000
ROW_BYTES = 192
STAGE_ROWS_OFF = 0
STAGE_PARAMS_OFF = 0x5FA00
STAGE_LIF_OFF = 0x6E140
PARAM_RECORD_BYTES = 144
BUNDLE_MAGIC = 0x42303150
SEC_WEIGHTS, SEC_PARAMS, SEC_LIF = 2, 3, 4


def die(msg):
    print("WEIGHT-LOADER-VECTORS: FAIL %s" % msg, file=sys.stderr)
    sys.exit(1)


def read_bundle(path):
    data = open(path, "rb").read()
    magic, version, hdr, total, nodes = struct.unpack_from("<IHHII", data, 0)
    if magic != BUNDLE_MAGIC or version != 2 or hdr != 512 or total != len(data):
        die("%s: not a version 2 P10 bundle" % path)
    secs = []
    for i in range(5):
        base = 0x54 + 40 * i
        off, n = struct.unpack_from("<II", data, base)
        sha = data[base + 8:base + 40]
        blob = data[off:off + n]
        if hashlib.sha256(blob).digest() != sha:
            die("%s: section %d SHA-256 mismatch" % (path, i))
        secs.append(blob)
    return secs


def hex_line(value, nbits):
    return ("%0*x" % (nbits // 4, value))


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("--repo-root", required=True, help="SoC_Camera_AI_FPGA directory")
    ap.add_argument("--out", required=True, help="output directory (outside the package)")
    ap.add_argument("--prog-dir", help="reuse a generated program directory")
    args = ap.parse_args()

    repo = os.path.abspath(args.repo_root)
    out = os.path.abspath(args.out)
    pkg = os.path.dirname(repo)
    if out == pkg or out.startswith(pkg + os.sep) or out == repo or out.startswith(repo + os.sep):
        die("refusing to write inside the package: %s" % out)
    os.makedirs(out, exist_ok=True)

    if args.prog_dir:
        prog = os.path.abspath(args.prog_dir)
    else:
        prog = os.path.join(out, "prog")
        os.makedirs(prog, exist_ok=True)
        gen = os.path.join(repo, "firmware", "target", "ae350_smoke", "tools", "gen_p10_program.py")
        cmd = [sys.executable, "-B", gen, "--repo-root", repo,
               "--out", os.path.join(prog, "program.bundle"),
               "--map", os.path.join(prog, "program.map.json"),
               "--hex-dir", os.path.join(prog, "hex")]
        env = dict(os.environ, PYTHONDONTWRITEBYTECODE="1")
        r = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, env=env)
        open(os.path.join(prog, "gen_p10_program.log"), "wb").write(r.stdout)
        if r.returncode != 0:
            sys.stderr.write(r.stdout.decode("utf-8", "replace"))
            die("gen_p10_program.py failed (rc=%d)" % r.returncode)

    secs = read_bundle(os.path.join(prog, "program.bundle"))
    amap = json.load(open(os.path.join(prog, "program.map.json")))
    weights, params, lif = secs[SEC_WEIGHTS], secs[SEC_PARAMS], secs[SEC_LIF]
    if len(weights) != STAGE_PARAMS_OFF or len(weights) % ROW_BYTES:
        die("weights section is %d B" % len(weights))
    n_rows_all = len(weights) // ROW_BYTES
    if amap["stage"]["base"] != "0x%08x" % STAGE_BASE:
        die("unexpected weight stage base %s" % amap["stage"]["base"])

    # ------------------------------------------------------------ weight stage image (DDR content)
    end = STAGE_LIF_OFF + len(lif)
    image = bytearray(((end + 31) // 32) * 32)
    image[STAGE_ROWS_OFF:STAGE_ROWS_OFF + len(weights)] = weights
    image[STAGE_PARAMS_OFF:STAGE_PARAMS_OFF + len(params)] = params
    image[STAGE_LIF_OFF:STAGE_LIF_OFF + len(lif)] = lif
    beats = [bytes(image[i:i + 32])[::-1].hex() for i in range(0, len(image), 32)]
    gen_hex = os.path.join(prog, "hex", "stage.hex256")
    if os.path.exists(gen_hex):
        theirs = [ln.strip() for ln in open(gen_hex) if ln.strip()]
        if theirs != beats:
            die("stage image rebuilt from the bundle differs from the generator's stage.hex256")

    vec = os.path.join(out, "vec")
    os.makedirs(vec, exist_ok=True)
    with open(os.path.join(vec, "wl_stage.hex256"), "w") as f:
        f.write("\n".join(beats) + "\n")
    with open(os.path.join(vec, "wl_exp_rows.hex"), "w") as f:
        for r in range(n_rows_all):
            f.write(weights[r * ROW_BYTES:(r + 1) * ROW_BYTES][::-1].hex() + "\n")

    # ------------------------------------------------------------ layers / groups
    models = {m["name"]: m for m in amap["models"]}
    conv = [n for n in amap["nodes"] if n["weight_rows"] > 0]
    layer_lines, pf_addr, pf_data = [], [], []
    n_req = n_cross = p_cross = s16 = rows_sum = 0
    for n in conv:
        m = models[n["model"]]
        row0 = m["wrow_base"] + n["weight_base"]
        rows = n["weight_rows"]
        if not (1 <= rows <= 512) or row0 + rows > n_rows_all:
            die("node %d rows %d..%d out of range" % (n["id"], row0, row0 + rows))
        rows_sum += rows
        layer_lines.append(hex_line((len(pf_addr) << 64) | (n["G"] << 48) | (n["id"] << 32) |
                                    (rows << 16) | row0, 96))
        # row requests: 8 beats each, the last one shorter, consecutive 256-B steps
        left, addr = 6 * rows, STAGE_BASE + ROW_BYTES * row0
        while left > 0:
            b = min(8, left)
            n_req += 1
            if (addr >> 12) != ((addr + 32 * b - 1) >> 12):
                n_cross += 1
            addr += 256
            left -= b
        for g in range(n["G"]):
            off = m["param_offset"] + 16 * n["param_base"] + PARAM_RECORD_BYTES * g
            paddr = STAGE_BASE + m["wparam_base"] + 16 * n["param_base"] + PARAM_RECORD_BYTES * g
            if paddr - STAGE_BASE != STAGE_PARAMS_OFF + off:
                die("node %d group %d: record address is inconsistent with the model table" % (n["id"], g))
            if paddr % 16:
                die("node %d group %d: record address 0x%x not a multiple of 16" % (n["id"], g, paddr))
            rec = params[off:off + PARAM_RECORD_BYTES]
            if len(rec) != PARAM_RECORD_BYTES:
                die("node %d group %d: record outside the params section" % (n["id"], g))
            if bytes(image[paddr - STAGE_BASE:paddr - STAGE_BASE + PARAM_RECORD_BYTES]) != rec:
                die("node %d group %d: stage image does not hold the bundle record" % (n["id"], g))
            words = struct.unpack("<36I", rec)
            val = 0
            for i in range(12):
                val |= words[i] << (32 * i)
                val |= (words[12 + i] & 0xFFFFFF) << (384 + 24 * i)
                val |= (words[24 + i] & 0x3F) << (672 + 6 * i)
            pf_addr.append(paddr)
            pf_data.append(val)
            ba = paddr & ~31
            if (ba >> 12) != ((ba + 5 * 32 - 1) >> 12):
                p_cross += 1
            if paddr % 32 == 16:
                s16 += 1
    with open(os.path.join(vec, "wl_layers.hex"), "w") as f:
        f.write("\n".join(layer_lines) + "\n")
    with open(os.path.join(vec, "wl_pf_addr.hex"), "w") as f:
        f.write("\n".join("%08x" % a for a in pf_addr) + "\n")
    with open(os.path.join(vec, "wl_exp_pf.hex"), "w") as f:
        f.write("\n".join(hex_line(v, 744) for v in pf_data) + "\n")
    meta = [len(beats), len(conv), len(pf_addr), rows_sum, n_req, n_cross, p_cross, s16]
    with open(os.path.join(vec, "wl_meta.hex"), "w") as f:
        f.write("\n".join("%08x" % v for v in meta) + "\n")

    print("WEIGHT-LOADER-VECTORS: stage %d beats (%d B), %d conv-like layers, %d rows (%d B), %d groups"
          % (len(beats), len(image), len(conv), rows_sum, rows_sum * ROW_BYTES, len(pf_addr)))
    print("WEIGHT-LOADER-VECTORS: %d weight requests of <= 8 beats, %d cross 4 KiB; %d param requests cross 4 KiB, "
          "%d of %d records start at offset 16 mod 32" % (n_req, n_cross, p_cross, s16, len(pf_addr)))
    print("WEIGHT-LOADER-VECTORS: PASS (%s)" % vec)
    return 0


if __name__ == "__main__":
    sys.exit(main())
