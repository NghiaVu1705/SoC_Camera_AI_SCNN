#!/usr/bin/env python3
"""p10_lif_ref.py - independent reference oracle & vector generator for eits_p10_lif_exec (VM-19).

Verifies coarse node 9 LIF fixed-point arithmetic (scaled32 -> leak3 -> clip S16 -> thr -> soft reset),
cold (case00, case01) and warm_chain (frame 0 -> frame 1) against $EITS_GOLDEN with SHA-256 checking,
and writes 256-bit beat hex vectors (+S1 packed 7,680 B spikes) outside the package.

Exit codes: 0 PASS, 1 FAIL, 2 usage, 3 BLOCKED (golden missing).
"""
import argparse
import os
import struct
import sys

sys.dont_write_bytecode = True
HERE = os.path.dirname(os.path.abspath(__file__))
VER = os.path.dirname(HERE)
FPGA = os.path.dirname(VER)
ANALYSIS = os.path.join(VER, "analysis")
sys.path.insert(0, HERE)
sys.path.insert(0, ANALYSIS)

import numpy as np
import golden_io as gio
import graph_ref_ops as gops

CH = 64
H = 24
W = 40
PLANE = H * W             # 960
TENSOR_BYTES = CH * PLANE # 61,440 B
S1_BYTES = TENSOR_BYTES // 8  # 7,680 B (240 beats)
CFG_PATH_REL = os.path.join("weights", "coarse.lif_cfg2944.bin")


def load_lif_cfg(fpga_root):
    p = os.path.join(fpga_root, CFG_PATH_REL)
    if not os.path.isfile(p):
        raise RuntimeError("missing %s" % p)
    raw = open(p, "rb").read()
    if len(raw) != 368:
        raise RuntimeError("expected 368B in %s, got %d" % (p, len(raw)))
    val = int.from_bytes(raw, "little")
    mult = np.zeros(CH, dtype=np.int64)
    sh = np.zeros(CH, dtype=np.int64)
    thr = np.zeros(CH, dtype=np.int64)
    for c in range(CH):
        w = (val >> (c * 46)) & ((1 << 46) - 1)
        m = w & ((1 << 24) - 1)
        s = (w >> 24) & 0x3F
        t = (w >> 30) & 0xFFFF
        if s > 55 or t == 0 or t > 32767:
            raise RuntimeError("illegal LIF cfg ch=%d sh=%d thr=%d" % (c, s, t))
        mult[c] = m
        sh[c] = s
        thr[c] = t
    return raw, mult, sh, thr


def lif_ref(cur_s8_chw, mult, sh, thr, state_valid, old_s16_chw=None):
    cur_sc, err = gops.scaled32(cur_s8_chw, mult, sh)
    if err:
        raise RuntimeError("scaled32 errors=%d" % err)
    spk, new_st, st_stats = gops.lif_step(cur_sc, old_s16_chw, thr, state_valid)
    if st_stats["thr_errors"]:
        raise RuntimeError("lif thr_errors=%d" % st_stats["thr_errors"])
    return spk.astype(np.uint8), new_st.astype("<i2"), st_stats


def pack_s1_chw(spk_u8_chw):
    """Pack [64, 24, 40] uint8 {0,1} into 7,680B: c*120 + y*5 + x//8, bit (x%8)."""
    arr = np.asarray(spk_u8_chw, dtype=np.uint8).reshape(CH, PLANE)
    # 960 = 120 * 8 pixels per channel; reshape to (64, 120, 8) and packbits bitorder='little'
    packed = np.packbits(arr.reshape(CH, PLANE // 8, 8), axis=2, bitorder="little")
    out = packed.tobytes()
    assert len(out) == S1_BYTES
    return out


def bytes_to_hex256(data, pad_to_32=True):
    rem = len(data) % 32
    if rem and pad_to_32:
        data = data + b"\x00" * (32 - rem)
    elif rem:
        raise ValueError("not a multiple of 32 bytes: %d" % len(data))
    lines = []
    for off in range(0, len(data), 32):
        beat = data[off:off + 32]
        lines.append(beat[::-1].hex())
    return "\n".join(lines) + "\n"


def check_golden():
    raw_cfg, mult, sh, thr = load_lif_cfg(FPGA)
    try:
        g = gio.Golden()
    except gio.GoldenBlocked as exc:
        print("P10_LIF_REF: BLOCKED:", exc)
        return 3

    # 1. case00 cold
    c0_in = np.frombuffer(g.node_output("coarse", "case00", 8).data, dtype=np.int8).reshape(CH, H, W)
    c0_exp_spk = np.frombuffer(g.node_output("coarse", "case00", 9).data, dtype=np.uint8).reshape(CH, H, W)
    c0_exp_st = np.frombuffer(g.state_out("coarse", "case00").data, dtype="<i2").reshape(CH, H, W)
    c0_spk, c0_st, st0 = lif_ref(c0_in, mult, sh, thr, False, None)
    assert np.array_equal(c0_spk, c0_exp_spk), "case00 spike mismatch"
    assert np.array_equal(c0_st, c0_exp_st), "case00 state_out mismatch"

    # 2. warm_chain frame1 warm (starting from case00 state_out, SHA-verified via golden_io)
    w1_state_in = np.frombuffer(g.state_in("coarse", "warm_frame1").data, dtype="<i2").reshape(CH, H, W)
    assert np.array_equal(w1_state_in, c0_st), "warm_chain frame1 state_in != case00 state_out"
    w1_in = np.frombuffer(g.node_output("coarse", "warm_frame1", 8).data, dtype=np.int8).reshape(CH, H, W)
    w1_exp_spk = np.frombuffer(g.node_output("coarse", "warm_frame1", 9).data, dtype=np.uint8).reshape(CH, H, W)
    w1_exp_st = np.frombuffer(g.state_out("coarse", "warm_frame1").data, dtype="<i2").reshape(CH, H, W)
    w1_spk, w1_st, st1 = lif_ref(w1_in, mult, sh, thr, True, c0_st)
    assert np.array_equal(w1_spk, w1_exp_spk), "warm_chain frame1 spike mismatch"
    assert np.array_equal(w1_st, w1_exp_st), "warm_chain frame1 state_out mismatch"

    # 3. case01 cold
    c1_in = np.frombuffer(g.node_output("coarse", "case01", 8).data, dtype=np.int8).reshape(CH, H, W)
    c1_exp_spk = np.frombuffer(g.node_output("coarse", "case01", 9).data, dtype=np.uint8).reshape(CH, H, W)
    c1_exp_st = np.frombuffer(g.state_out("coarse", "case01").data, dtype="<i2").reshape(CH, H, W)
    c1_spk, c1_st, stc1 = lif_ref(c1_in, mult, sh, thr, False, None)
    assert np.array_equal(c1_spk, c1_exp_spk), "case01 cold spike mismatch"
    assert np.array_equal(c1_st, c1_exp_st), "case01 cold state_out mismatch"
    assert not np.array_equal(w1_spk, c1_spk), "warm_frame1 vs cold case01 should differ"

    print("P10_LIF_REF: case00 cold spikes=%d; warm_chain frame1 spikes=%d; case01 cold spikes=%d (all bit-exact!)"
          % (st0["spikes"], st1["spikes"], stc1["spikes"]))
    return 0


def cmd_gen(out_dir):
    rc = check_golden()
    if rc != 0:
        return rc
    raw_cfg, _, _, _ = load_lif_cfg(FPGA)
    g = gio.Golden()
    os.makedirs(out_dir, exist_ok=True)

    with open(os.path.join(out_dir, "lif_cfg.hex256"), "w") as fh:
        fh.write(bytes_to_hex256(raw_cfg, pad_to_32=True))

    cases = [
        ("case00",
         g.node_output("coarse", "case00", 8).data,
         np.frombuffer(g.node_output("coarse", "case00", 9).data, dtype=np.uint8)),
        ("warm1",
         g.node_output("coarse", "warm_frame1", 8).data,
         np.frombuffer(g.node_output("coarse", "warm_frame1", 9).data, dtype=np.uint8)),
        ("case01",
         g.node_output("coarse", "case01", 8).data,
         np.frombuffer(g.node_output("coarse", "case01", 9).data, dtype=np.uint8)),
    ]
    for name, raw_in, spk_u8 in cases:
        assert len(raw_in) == TENSOR_BYTES
        with open(os.path.join(out_dir, "lif_%s_in.hex256" % name), "w") as fh:
            fh.write(bytes_to_hex256(raw_in, pad_to_32=False))
        s1_bytes = pack_s1_chw(spk_u8)
        with open(os.path.join(out_dir, "lif_%s_exp.hex256" % name), "w") as fh:
            fh.write(bytes_to_hex256(s1_bytes, pad_to_32=False))
    print("P10_LIF_REF: wrote cfg + case00/warm1/case01 hex256 vectors to %s" % out_dir)
    return 0


def main():
    ap = argparse.ArgumentParser()
    sub = ap.add_subparsers(dest="cmd", required=True)
    sub.add_parser("selftest")
    g = sub.add_parser("gen")
    g.add_argument("--out", required=True)
    args = ap.parse_args()
    if args.cmd == "selftest":
        return check_golden()
    if args.cmd == "gen":
        return cmd_gen(args.out)
    return 2


if __name__ == "__main__":
    sys.exit(main())
