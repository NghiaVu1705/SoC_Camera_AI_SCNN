#!/usr/bin/env python3
"""fw3_rtl_xcheck.py - the RTL head writer (src/rtl_p10/eits_p10_head_writer.v) against the Spec D.8 oracle.

Generates the golden head streams (fw3_oracle), simulates tb_fw3v_headw.v with iverilog for ring sizes 8192 (payload and head
wrap, backpressure) and 1 MiB, and compares every committed record - head bytes, zero padded payload, commit length and the
ring offset - with the oracle record.  Exit 0 PASS, 1 FAIL, 3 BLOCKED (iverilog / golden data missing).

    fw3_rtl_xcheck.py --work DIR [--rtl FILE] [--rings 8192,1048576] [--heads helmet,plate,ocr,vehicle,rider]
"""
import argparse
import hashlib
import os
import shutil
import subprocess
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import fw3_oracle as o  # noqa: E402


def streams(which):
    out = []
    for model, case, node, name in (("helmet", "case00", o.NODE_HELMET, "logits"), ("plate", "case01", o.NODE_PLATE, "corners"),
                                    ("ocr", "case00", o.NODE_OCR, "ctc_head"), ("coarse", "case01", o.NODE_VEHICLE, "vehicle_head"),
                                    ("coarse", "case01", o.NODE_RIDER, "rider_head")):
        key = {"logits": "helmet", "corners": "plate", "ctc_head": "ocr", "vehicle_head": "vehicle", "rider_head": "rider"}[name]
        if key not in which:
            continue
        shape, vals, _ = o.golden_head(model, case, name)
        C, H, W = shape
        mcode = o.HEADS[model][0]
        frs = o.engine_fragments(vals, C, H, W)
        recs = o.head_records(frs, mcode, 0x1234 + node, node, C, H, W)
        out.append((key, recs, (mcode, 0x1234 + node, node, C, H, W)))
    return out


def write_mem(work, recs, info):
    mcode, frame, node, C, H, W = info
    with open(os.path.join(work, "desc.mem"), "w") as f:
        for r in recs:
            h = r.fields()
            word = ((h["model"] << 152) | (h["frame_id"] << 136) | (h["node"] << 128) | (h["group"] << 120) | (h["flags"] << 112) |
                    (h["C"] << 96) | (h["H"] << 80) | (h["W"] << 64) | (h["tile_y"] << 48) | (h["tile_x"] << 32) | h["byte_len"])
            f.write("%040x\n" % word)
    nb = 0
    with open(os.path.join(work, "beats.mem"), "w") as f:
        for r in recs:
            p = r.payload
            for i in range(0, len(p), 32):
                f.write(bytes(reversed(p[i:i + 32])).hex() + "\n")
                nb += 1
    return nb


def parse_log(path):
    recs = []
    cur = None
    for line in open(path):
        line = line.strip()
        if line.startswith("REC "):
            _, idx, off, ln, wr = line.split()
            cur = dict(idx=int(idx), off=int(off), len=int(ln), wr=int(wr), data=b"")
            recs.append(cur)
        elif line:
            cur["data"] += bytes(reversed(bytes.fromhex(line)))
    return recs


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=True)
    ap.add_argument("--rtl", default=os.path.join(o.FPGA, "src", "rtl_p10", "eits_p10_head_writer.v"))
    ap.add_argument("--rings", default="8192,1048576")
    ap.add_argument("--heads", default="helmet,plate,ocr,vehicle,rider")
    a = ap.parse_args()
    iv, vvp = shutil.which("iverilog"), shutil.which("vvp")
    if not iv or not vvp:
        print("FW3-RTL-XCHECK: BLOCKED missing tool: iverilog/vvp")
        return 3
    try:
        o.golden()
    except Exception as e:
        print("FW3-RTL-XCHECK: BLOCKED golden data: %s" % e)
        return 3
    os.makedirs(a.work, exist_ok=True)
    print("FW3-RTL-XCHECK: RTL %s sha256 %s" % (os.path.basename(a.rtl), hashlib.sha256(open(a.rtl, "rb").read()).hexdigest()[:16]))
    checks = errors = 0
    for ring in [int(x) for x in a.rings.split(",")]:
        exe = os.path.join(a.work, "tb_%d.vvp" % ring)
        r = subprocess.run([iv, "-g2012", "-o", exe, "-P", "tb_fw3v_headw.RING=%d" % ring, os.path.join(HERE, "tb_fw3v_headw.v"), a.rtl],
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
        if r.returncode != 0:
            print(r.stdout[-1500:])
            print("FW3-RTL-XCHECK: BLOCKED the RTL does not compile (its owner may be editing it)")
            return 3
        for key, recs, info in streams(a.heads.split(",")):
            nb = write_mem(a.work, recs, info)
            logp = os.path.join(a.work, "log_%s_%d.txt" % (key, ring))
            r = subprocess.run([vvp, exe, "+NREC=%d" % len(recs), "+NBEATS=%d" % nb, "+LOG=" + logp], cwd=a.work, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, universal_newlines=True)
            done = [l for l in r.stdout.splitlines() if l.startswith("HEADW")]
            got = parse_log(logp) if os.path.exists(logp) else []
            checks += 1
            ok = len(got) == len(recs) and done and "HEADW-DONE" in done[-1] and "fault=0" in done[-1] and "bad_mask=0" in done[-1]
            if not ok:
                errors += 1
                print("  FAIL %s ring %d: %s (logged %d of %d)" % (key, ring, done[-1] if done else r.stdout[-300:], len(got), len(recs)))
                continue
            off = 0
            nbad = 0
            for i, (rec, g) in enumerate(zip(recs, got)):
                checks += 4
                want = rec.wire()
                exp_off = off % ring
                if g["len"] != rec.total:
                    errors += 1; nbad += 1
                    print("  FAIL %s ring %d rec %d: commit_len %d, oracle %d" % (key, ring, i, g["len"], rec.total))
                if g["off"] != exp_off:
                    errors += 1; nbad += 1
                    print("  FAIL %s ring %d rec %d: commit offset %d, oracle %d" % (key, ring, i, g["off"], exp_off))
                if g["data"][:32] != want[:32]:
                    errors += 1; nbad += 1
                    print("  FAIL %s ring %d rec %d: head differs:\n    rtl    %s\n    oracle %s" % (key, ring, i, g["data"][:32].hex(), want[:32].hex()))
                if g["data"][32:] != want[32:]:
                    errors += 1; nbad += 1
                    d = next((k for k in range(min(len(g["data"]), len(want))) if g["data"][k] != want[k]), -1)
                    print("  FAIL %s ring %d rec %d: payload differs at byte %d" % (key, ring, i, d))
                off += rec.total
                if nbad > 6:
                    break
            tot = sum(r_.total for r_ in recs)
            print("FW3-RTL-XCHECK: %-8s ring %7d: %3d records, %7d bytes, %s | %s" % (key, ring, len(recs), tot, "OK" if nbad == 0 else "MISMATCH", done[-1][:120]))
    print("FW3-RTL-XCHECK: %s checks=%d errors=%d" % ("PASS" if errors == 0 else "FAIL", checks, errors))
    return 0 if errors == 0 else 1


if __name__ == "__main__":
    sys.exit(main())
