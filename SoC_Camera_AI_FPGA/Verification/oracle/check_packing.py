#!/usr/bin/env python3
"""Bit-exact packing check for hw_handoff weight files (P10 DV phase 1).

Verifies, with the standard library only:
  * every file in weights/SHA256SUMS.txt has the recorded SHA-256;
  * ROWS192 .bin <-> .hex32 <-> .hex256 are the same bytes under the documented
    little-endian / lowest-address-byte-last hex rule;
  * each layer segment in .bin has the SHA-256, byte count and offset recorded in
    weights/weights_manifest.json; segments are contiguous and sum to the file;
  * PARAM_G12 .bin <-> .hex32 are the same bytes and every layer segment matches
    the manifest (36 u32 per 12-lane group);
  * LIF_CFG2944 .bin <-> .hex2944 are the same bits (64 x 46 bit records).
It does not use the RTL and does not need the missing golden package.

Usage: check_packing.py [PROJECT_ROOT]
Exit 0 only when errors==0 and checks>0.
"""
import hashlib
import json
import os
import re
import sys

CHECKS = 0
ERRORS = 0


def check(cond, msg):
    global CHECKS, ERRORS
    CHECKS += 1
    if not cond:
        ERRORS += 1
        print("PACKING: MISMATCH " + msg)


def read_bytes(path):
    with open(path, "rb") as f:
        return f.read()


def sha(data):
    return hashlib.sha256(data).hexdigest()


def parse_hex32(path, nbytes):
    """One 32-bit word per line, lowest-address byte = least significant byte."""
    out = bytearray()
    with open(path, "r") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            word = int(line, 16)
            out += word.to_bytes(4, "little")
    return bytes(out[:nbytes])


def parse_hex256(path, nbytes):
    """One 256-bit beat per line, lowest-address byte = least significant byte."""
    out = bytearray()
    with open(path, "r") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            beat = int(line, 16)
            out += beat.to_bytes(32, "little")
    return bytes(out[:nbytes])


def parse_hex2944(path, nbytes):
    out = bytearray()
    with open(path, "r") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            rec = int(line, 16)
            out += rec.to_bytes(368, "little")
    return bytes(out[:nbytes])


def main():
    root = sys.argv[1] if len(sys.argv) > 1 else os.path.join(
        os.path.dirname(os.path.abspath(__file__)), "..", "..")
    root = os.path.abspath(root)
    wdir = os.path.join(root, "weights")
    manifest = json.load(open(os.path.join(wdir, "weights_manifest.json")))
    print("PACKING: root=%s" % root)

    # 1. SHA256SUMS.txt
    sums_path = os.path.join(wdir, "SHA256SUMS.txt")
    nsums = 0
    with open(sums_path, "r") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            m = re.match(r"^([0-9a-fA-F]{64})\s+\*?(.+)$", line)
            check(m is not None, "malformed SHA256SUMS line: %r" % line)
            if not m:
                continue
            want, rel = m.group(1).lower(), m.group(2).strip()
            path = os.path.join(wdir, os.path.basename(rel))
            check(os.path.isfile(path), "missing file %s" % path)
            if os.path.isfile(path):
                got = sha(read_bytes(path))
                check(got == want, "%s sha %s != %s" % (rel, got, want))
            nsums += 1
    print("PACKING: sha256sums files=%d" % nsums)

    # 2. per-model cross-format + manifest segment checks
    for model in ("coarse", "helmet", "plate", "ocr"):
        m = manifest["models"][model]
        rows = bytearray()
        params = bytearray()

        # ROWS192
        rb = read_bytes(os.path.join(root, m["rows192"]["file"]))
        check(len(rb) == m["rows192"]["bytes"], "%s rows192 bytes" % model)
        check(len(rb) == m["rows192"]["rows"] * 192, "%s rows192 rows*192" % model)
        h32 = parse_hex32(os.path.join(root, m["rows192"]["hex32"]["file"]), len(rb))
        h256 = parse_hex256(os.path.join(root, m["rows192"]["hex256"]["file"]), len(rb))
        check(h32 == rb, "%s rows192 hex32 != bin" % model)
        check(h256 == rb, "%s rows192 hex256 != bin" % model)
        check(len(h256) == len(rb), "%s rows192 hex256 length" % model)

        # PARAM_G12
        pb = read_bytes(os.path.join(root, m["params_g12"]["file"]))
        check(len(pb) == m["params_g12"]["bytes"], "%s params bytes" % model)
        ph = parse_hex32(os.path.join(root, m["params_g12"]["hex32"]["file"]), len(pb))
        check(ph == pb, "%s params hex32 != bin" % model)

        # per-layer segments
        row_off = 0
        par_off = 0
        row_total = 0
        grp_total = 0
        for layer in m["layers"]:
            r = layer["rows192"]
            if r is not None:
                seg = rb[r["offset_bytes"]:r["offset_bytes"] + r["nbytes"]]
                check(sha(seg) == r["sha256"],
                      "%s layer %s rows192 sha" % (model, layer["name"]))
                check(r["offset_bytes"] == row_off,
                      "%s layer %s rows192 offset %d != %d" %
                      (model, layer["name"], r["offset_bytes"], row_off))
                check(r["nbytes"] == r["rows"] * 192,
                      "%s layer %s rows*192" % (model, layer["name"]))
                check(r["G"] * r["K"] == r["rows"],
                      "%s layer %s G*K != rows" % (model, layer["name"]))
                check(r["beats256"] * 32 == r["nbytes"],
                      "%s layer %s beats256*32" % (model, layer["name"]))
                check(r["words32"] * 4 == r["nbytes"],
                      "%s layer %s words32*4" % (model, layer["name"]))
                row_off += r["nbytes"]
                row_total += r["rows"]
            p = layer.get("params_g12")
            if p is not None:
                seg = pb[p["offset_bytes"]:p["offset_bytes"] + p["nbytes"]]
                check(sha(seg) == p["sha256"],
                      "%s layer %s params sha" % (model, layer["name"]))
                check(p["offset_bytes"] == par_off,
                      "%s layer %s params offset %d != %d" %
                      (model, layer["name"], p["offset_bytes"], par_off))
                check(p["nbytes"] == p["groups"] * 144,
                      "%s layer %s groups*144" % (model, layer["name"]))
                par_off += p["nbytes"]
                grp_total += p["groups"]
        check(row_off == len(rb), "%s rows192 segments sum %d != %d" %
              (model, row_off, len(rb)))
        check(row_total == m["rows192"]["rows"], "%s rows total" % model)
        check(par_off == len(pb), "%s params segments sum %d != %d" %
              (model, par_off, len(pb)))

        # zero padding in the rows: spare channels and K tail must be zero. The
        # manifest gives no per-layer flat layout here, so this check is limited
        # to the last 64 B of every row being the documented 256-bit alignment
        # padding only when rows*192 is not a multiple of 64 (always is), i.e. no
        # extra check. The per-layer SHA segments are the authoritative check.

        # LIF_CFG2944 (coarse only)
        if m.get("lif_cfg2944"):
            lb = read_bytes(os.path.join(root, m["lif_cfg2944"]["file"]))
            check(len(lb) == m["lif_cfg2944"]["bytes"], "%s lif bytes" % model)
            lh = parse_hex2944(os.path.join(root, m["lif_cfg2944"]["hex2944"]["file"]),
                               len(lb))
            check(lh == lb, "%s lif hex2944 != bin" % model)
            check(len(lb) == 368, "%s lif 64*46 bit = 368 B" % model)
            # each 46-bit record: M[23:0], SH[29:24], threshold[45:30]
            nonzero_thr = 0
            for ch in range(64):
                rec = int.from_bytes(lb[ch * 46 // 8:(ch * 46 + 45) // 8 + 1], "little")
                rec = (rec >> ((ch * 46) % 8)) & ((1 << 46) - 1)
                if (rec >> 30) & 0xFFFF:
                    nonzero_thr += 1
            check(nonzero_thr > 0, "%s lif thresholds all zero" % model)
        print("PACKING: model=%s rows=%d groups=%d rowsB=%d paramsB=%d" %
              (model, row_total, grp_total, len(rb), len(pb)))

    if ERRORS == 0:
        print("PACKING: PASS checks=%d errors=0" % CHECKS)
        return 0
    print("PACKING: FAIL checks=%d errors=%d" % (CHECKS, ERRORS))
    return 1


if __name__ == "__main__":
    sys.exit(main())
