#!/usr/bin/env python3
"""fw3_mutants.py - mutation campaign of the FW3 verification suite against the author's sources.

For every mutant a copy of the firmware tree is made below --work, ONE source file is damaged (an exact textual edit,
asserted to match exactly once), and then both test sets run on the damaged copy:
    author : the author's own host tests, via make (-o host-fw3-gen: vectors are copied from a baseline run)
    mine   : run_fw3_tests.sh of this suite with FW3_SRC pointing at the damaged src directory
A mutant is KILLED by a test set when the set fails (non-zero exit, crash or timeout).  Mutants that make the code not compile
are INVALID and excluded.  Survivors are the test weaknesses to inspect (equivalent mutants are marked by hand in the list).

    fw3_mutants.py --work DIR --vec DIR --author-vec DIR [--jobs N] [--only id,id] [--list] [--no-author] [--no-mine]

Nothing is written into the package.  Standard library only; python3 -B.
"""
import argparse
import concurrent.futures
import json
import os
import re
import shutil
import subprocess
import sys
import time

sys.dont_write_bytecode = True

HERE = os.path.dirname(os.path.abspath(__file__))
FPGA = os.path.normpath(os.path.join(HERE, "..", "..", ".."))
AE = os.path.join(FPGA, "firmware", "target", "ae350_smoke")

# (id, file, [(old, new), ...], description, equivalent?)
M = []


def mut(mid, fname, edits, desc, equivalent=False):
    if isinstance(edits, tuple):
        edits = [edits]
    M.append((mid, fname, edits, desc, equivalent))


# ------------------------------------------------------------------------------------------------ eits_head.c
H = "eits_head.c"
mut("H01", H, ("return (channels + EITS_HEAD_LANES - 1u) / EITS_HEAD_LANES;", "return channels / EITS_HEAD_LANES;"), "groups(): no round up")
mut("H02", H, ("return rest < EITS_HEAD_LANES ? rest : EITS_HEAD_LANES;", "return EITS_HEAD_LANES;"), "lanes(): last group always 12 lanes")
mut("H03", H, ("return (bytes + (EITS_HEAD_ALIGN - 1u)) & ~(EITS_HEAD_ALIGN - 1u);", "return (bytes + EITS_HEAD_ALIGN) & ~(EITS_HEAD_ALIGN - 1u);"), "pad32(): pads exact multiples too")
mut("H04", H, ("return EITS_HEAD_ALIGN + eits_head_pad32(byte_len);", "return eits_head_pad32(byte_len);"), "ack_len(): head size forgotten")
mut("H05", H, ("if (pad != 0u)\n        crc = eits_crc32_update(crc, zeros, pad);", "if (pad == 0u)\n        crc = eits_crc32_update(crc, zeros, pad);"), "payload_crc(): padding not included")
mut("H06", H, ("wr16(p + 0x18u, record->tile_y);\n    wr16(p + 0x1Au, record->tile_x);", "wr16(p + 0x18u, record->tile_x);\n    wr16(p + 0x1Au, record->tile_y);"), "pack(): tile_y/tile_x swapped")
mut("H07", H, ("record->group = p[0x0Du];", "record->group = p[0x0Cu];"), "parse(): group read from the node byte")
mut("H08", H, ("if ((r->flags & EITS_HEAD_FLAGS_RESERVED) != 0u)", "if (0)"), "check(): reserved flag bits not checked")
mut("H09", H, ("r->byte_len % (4u * lanes) != 0u", "r->byte_len % 4u != 0u"), "check(): byte_len only a multiple of 4")
mut("H10", H, ("if (cols > EITS_HEAD_TILE_COLS)\n        cols = EITS_HEAD_TILE_COLS;", "if (0)\n        cols = EITS_HEAD_TILE_COLS;"), "fragment(): tile width not limited to 16")
mut("H11", H, ("if ((uint32_t)r->tile_y + rows > r->H)", "if ((uint32_t)r->tile_y + rows >= r->H)"), "fragment(): tile touching the last row refused")
mut("H12", H, ("if (eits_head_payload_crc(payload, payload_bytes) != r->crc32)", "if (0)"), "validate(): CRC not compared")
mut("H13", H, ("if (eits_head_pad32(r->byte_len) > EITS_HEAD_MAX_PAYLOAD)", "if (eits_head_pad32(r->byte_len) >= EITS_HEAD_MAX_PAYLOAD)"), "fragment(): 6144 B refused")
mut("H14", H, ("if (r->dtype != EITS_HEAD_DTYPE_S32)", "if (0)"), "check(): dtype not checked")
mut("H15", H, ("if (pixels % cols != 0u)", "if (0)"), "fragment(): pixels not a multiple of the tile width")
mut("H16", H, ("record->tile_y = rd16(p + 0x18u);\n    record->tile_x = rd16(p + 0x1Au);", "record->tile_y = rd16(p + 0x1Au);\n    record->tile_x = rd16(p + 0x18u);"), "parse(): tile_y/tile_x swapped")
mut("H17", H, ("if (r->C == 0u || r->H == 0u || r->W == 0u)", "if (r->C == 0u || r->H == 0u)"), "check(): W = 0 not refused")
mut("H18", H, ("if (r->tile_y >= r->H || r->tile_x >= r->W)", "if (r->tile_y > r->H || r->tile_x > r->W)"), "fragment(): tile at the plane edge accepted (division by zero)")
mut("H19", H, ("if (r->byte_len != payload_bytes || (!payload && payload_bytes != 0u))", "if ((!payload && payload_bytes != 0u))"), "validate(): payload_bytes not compared with byte_len")
mut("H20", H, ("record->crc32 = eits_head_payload_crc(payload, payload_bytes);", "record->crc32 = eits_crc32(payload, payload_bytes);"), "pack(): CRC over the unpadded payload")

# ------------------------------------------------------------------------------------------------ eits_p10_headasm.c
A = "eits_p10_headasm.c"
mut("A01", A, ("a->ring.ack(a->ring.ctx, total);\n    a->rd", "a->ring.ack(a->ring.ctx, total - EITS_HEAD_ALIGN);\n    a->rd"), "ACK without the 32 B head")
mut("A02", A, ("if (rect_overlaps(s, &r, &g))", "if (0)"), "overlap check removed")
mut("A03", A, [("    uint32_t padded = eits_head_pad32(r.byte_len);", "    a->ring.ack(a->ring.ctx, total);\n    uint32_t padded = eits_head_pad32(r.byte_len);"),
               ("    eits_p10_mem_fence();\n    a->ring.ack(a->ring.ctx, total);\n", "    eits_p10_mem_fence();\n")], "ACK before the payload is read (use after release)")
mut("A04", A, ("ring_read(a, (a->rd + EITS_HEAD_ALIGN) % a->size, payload, padded);", "ring_read(a, a->rd + EITS_HEAD_ALIGN, payload, padded);"), "payload start does not wrap at the ring end")
mut("A05", A, ("uint32_t k = a->size - off;", "uint32_t k = n;"), "ring_read does not split at the ring end")
mut("A06", A, ("if (crc32_bytes(payload, padded) != r.crc32)", "if (0)"), "CRC not checked")
mut("A07", A, ("if (payload[i] != 0u)", "if (0)"), "padding not checked")
mut("A08", A, ("} else if ((r.flags & EITS_HEAD_FLAG_FIRST) != 0u) {", "} else if (0) {"), "FIRST accepted on later records")
mut("A09", A, ("if (s->bytes != 4u * s->e.C * s->e.H * s->e.W || s->cells != s->cells_total)", "if (0)"), "LAST accepted with fragments missing")
mut("A10", A, ("if (r.frame_id != a->frame_id)", "if (0)"), "frame_id not checked")
mut("A11", A, ("if (r.model != a->model)", "if (0)"), "model not checked")
mut("A12", A, ("uint32_t row = ((uint32_t)r->group * s->e.H + r->tile_y + py) * s->e.W + r->tile_x;\n        for (uint32_t px = 0u; px < g->cols; px++)\n            if (cell_get",
               "uint32_t row = ((uint32_t)0 * s->e.H + r->tile_y + py) * s->e.W + r->tile_x;\n        for (uint32_t px = 0u; px < g->cols; px++)\n            if (cell_get"), "overlap test ignores the group")
mut("A13", A, ("uint32_t c0 = (uint32_t)r->group * EITS_HEAD_LANES;", "uint32_t c0 = (uint32_t)r->group * (EITS_HEAD_LANES - 1u);"), "channel base of a group is 11")
mut("A14", A, ("if (avail > a->size)\n            return fail(a, EITS_HEADASM_E_RING);", "if (0)\n            return fail(a, EITS_HEADASM_E_RING);"), "avail above the ring size accepted")
mut("A15", A, ("if (a->status == 0)\n        a->status = code;", "a->status = code;"), "error not sticky (last error wins)")
mut("A16", A, ("a->status = 0;\n    a->armed = 1u;", "a->armed = 1u;"), "begin() keeps the old error")
mut("A17", A, ("offset >= a->size", "offset > a->size"), "seek accepts offset == size")
mut("A18", A, ("        if (a->slot[i].state != SLOT_DONE)\n            return 0;", "        if (0)\n            return 0;"), "complete() ignores the head state")
mut("A19", A, ("} else if (s->cells == s->cells_total) {", "} else if (0) {"), "complete head without LAST accepted")
mut("A20", A, ("if (total > avail)\n        return fail(a, EITS_HEADASM_E_RING);", "if (0)\n        return fail(a, EITS_HEADASM_E_RING);"), "record longer than avail accepted")
mut("A21", A, ("eits_p10_ddr_wr32(word, rd_le32(p));", "eits_p10_ddr_wr32(word, rd_le32(p) ^ ((l == 0u && px == 0u && py == 0u) ? 1u : 0u));"), "first element of every fragment corrupted")
mut("A22", A, ("c = (c & 1u) ? (c >> 1) ^ 0xEDB88320u : (c >> 1);", "c = (c & 1u) ? (c >> 1) ^ 0xEDB88321u : (c >> 1);"), "CRC table polynomial off by one bit")
mut("A23", A, ("ring_bytes < EITS_HEAD_ALIGN + EITS_HEAD_MAX_PAYLOAD", "ring_bytes <= EITS_HEAD_ALIGN + EITS_HEAD_MAX_PAYLOAD"), "ring of exactly the largest record refused")
mut("A24", A, ("if (a->slot[i].e.node_id == e->node_id)\n            return EITS_HEADASM_E_ARG;", "if (0)\n            return EITS_HEADASM_E_ARG;"), "same node armed twice")
mut("A25", A, ("if (tensor > 0xFFFFFFFFu || cells > 0xFFFFFFFFu || !e->cover || e->cover_bytes < cover)", "if (!e->cover || e->cover_bytes < cover)"), "size overflow of 4*C*H*W not refused")
mut("A26", A, ("e->dst_bytes < tensor))", "e->dst_bytes <= tensor))"), "destination of exactly 4*C*H*W refused")
mut("A27", A, ("uint32_t pix = ((uint32_t)r->tile_y + py) * s->e.W + (uint32_t)r->tile_x + px;", "uint32_t pix = ((uint32_t)r->tile_y + py) * s->e.W + (uint32_t)r->tile_x + (g->cols - 1u - px);"), "columns of a fragment mirrored")
mut("A28", A, ("s->cells += g.pixels;", "s->cells += 1u;"), "pixel count of a head wrong")
mut("A29", A, ("if ((r.flags & EITS_HEAD_FLAG_FIRST) == 0u)\n            return fail(a, EITS_HEADASM_E_FIRST);", "if (0)\n            return fail(a, EITS_HEADASM_E_FIRST);"), "first record without FIRST accepted")
mut("A30", A, ("if (s->state == SLOT_DONE)\n        return fail(a, EITS_HEADASM_E_LAST);", "if (0)\n        return fail(a, EITS_HEADASM_E_LAST);"), "record after LAST accepted")
mut("A31", A, ("a->rd = (a->rd + total) % a->size;", "a->rd = (a->rd + total) & (a->size - 1u);"), "read offset wrap by mask (wrong for sizes that are not a power of two)")
mut("A32", A, ("if (avail < EITS_HEAD_ALIGN)\n            break;", "if (avail <= EITS_HEAD_ALIGN)\n            break;"), "a ring holding exactly one head is not read")

# ------------------------------------------------------------------------------------------------ eits_decode.c
D = "eits_decode.c"
mut("D01", D, ("if (v > self)", "if (v >= self)"), "peak: ties are not peaks")
mut("D02", D, ("if (score_of(m, obj) < m->threshold_q16)", "if (score_of(m, obj) <= m->threshold_q16)"), "threshold: score == threshold refused")
mut("D03", D, ("if ((int64_t)obj < gate)", "if ((int64_t)obj <= gate)"), "gate: raw == gate refused")
mut("D04", D, ("int32_t lw = clamp_ln(m, scaled(m, m->box_w_ch, RAW(raw, (uint32_t)m->box_w_ch * hw + idx)));", "int32_t lw = scaled(m, m->box_w_ch, RAW(raw, (uint32_t)m->box_w_ch * hw + idx));"), "log-box clamp of w removed")
mut("D05", D, ("eits_iou_q16(&out[j], &out[i]) > nms_iou(m)", "eits_iou_q16(&out[j], &out[i]) >= nms_iou(m)"), "NMS: IoU == 1/2 suppressed")
mut("D06", D, ("d[j - 1u].score_q16 < key.score_q16", "d[j - 1u].score_q16 <= key.score_q16"), "sort not stable")
mut("D07", D, ("(v + EITS_Q16_ONE / 2) / EITS_Q16_ONE", "v / EITS_Q16_ONE"), "rounding of positive values truncated")
mut("D08", D, (">> (EITS_DECODE_UNIT_FRAC_BITS - 16u);\n    else", ">> (EITS_DECODE_UNIT_FRAC_BITS - 15u);\n    else"), "unit applied twice as large")
mut("D09", D, ("cls >= EITS_Q16_ONE / 2 ? 1u : 0u", "cls > EITS_Q16_ONE / 2 ? 1u : 0u"), "class: logit 0 is the lower class")
mut("D10", D, ("ax2 = a->x + a->w,", "ax2 = a->x + a->w - 1,"), "IoU: right edge of box a off by one")
mut("D11", D, ("if (d.score_q16 > out[worst].score_q16)", "if (d.score_q16 >= out[worst].score_q16)"), "capacity: equal score replaces")
mut("D12", D, ("if (m->topk && keep > m->topk)", "if (m->topk && keep >= m->topk)"), "top-k keeps k-1")
mut("D13", D, ("int32_t dx = scaled(m, m->box_cx_ch, RAW(raw, (uint32_t)m->box_cx_ch * hw + idx));", "int32_t dx = scaled(m, m->box_cy_ch, RAW(raw, (uint32_t)m->box_cy_ch * hw + idx));"), "dx read from the dy channel")
mut("D14", D, ("int64_t cy_q16 = (((int64_t)row * EITS_Q16_ONE + dy) * stride_q16) >> 16;", "int64_t cy_q16 = (((int64_t)row * EITS_Q16_ONE + dy) * EITS_Q16_ONE) >> 16;"), "cy not multiplied by the stride")
mut("D15", D, ("m->visibility_ch = EITS_DECODE_HEAD_CH_VIS;", "m->visibility_ch = EITS_DECODE_HEAD_CH_TO_RIDER_DX;"), "visibility from the wrong channel")
mut("D16", D, ("    return lo;\n}", "    return lo + 1;\n}"), "gate one above the crossing")
mut("D17", D, ("d->x = (int16_t)(d->cx - d->w / 2);", "d->x = (int16_t)(d->cx - d->w / 2 + 1);"), "x = cx - w/2 + 1")
mut("D18", D, ("vis >= EITS_Q16_ONE / 2 ? 1u : 0u", "vis > EITS_Q16_ONE / 2 ? 1u : 0u"), "visibility: logit 0 is not visible")
mut("D19", D, ("if (d->w < 1)\n        d->w = 1;", "if (d->w < 2)\n        d->w = 2;"), "minimum box width 2")
mut("D20", D, ("int64_t cx_q16 = (((int64_t)col * EITS_Q16_ONE + dx) * stride_q16) >> 16;", "int64_t cx_q16 = (((int64_t)col * EITS_Q16_ONE + eits_clamp_q16(dx, -4 * EITS_Q16_ONE, 6 * EITS_Q16_ONE)) * stride_q16) >> 16;"), "centre offset clamped like the size (not in the contract)")
mut("D21", D, ("if (m->channels == 0u || m->channels > 16u ||", "if (m->channels == 0u ||"), "channel count above 16 accepted")
mut("D22", D, ("if (count)\n        *count = 0u;\n    if (!m || !raw || !out || capacity == 0u)", "if (!m || !raw || !out || capacity == 0u)"), "count not cleared on bad arguments")

# ------------------------------------------------------------------------------------------------ eits_p10_roi.c
R = "eits_p10_roi.c"
mut("R01", R, ("        if (v > best) {\n            second = best;", "        if (v >= best) {\n            second = best;"), "helmet: ties go to the higher class")
mut("R02", R, ("        prev = win[t];                         /* a blank updates 'previous' too: A, blank, A is AA */", "        if (win[t] != EITS_P10_OCR_BLANK) prev = win[t];"), "OCR: blank does not update previous")
mut("R03", R, ("uint8_t prev = EITS_P10_OCR_BLANK, len = 0u;", "uint8_t prev = 0u, len = 0u;"), "OCR: previous starts at class 0")
mut("R04", R, ("if (v > best_v) {                       /* strictly greater: ties keep the first cell in raster order */", "if (v >= best_v) {"), "plate: ties go to the last cell")
mut("R05", R, ("{ EITS_DECODE_PLATE_CH_TL_X, EITS_DECODE_PLATE_CH_TR_X,", "{ EITS_DECODE_PLATE_CH_TR_X, EITS_DECODE_PLATE_CH_TL_X,"), "plate: TL and TR x channels swapped")
mut("R06", R, ("n[2] = c1 - (w1 >> 1);", "n[2] = c1;"), "homography: half-pixel shift of h2 missing")
mut("R07", R, ("if (cross <= 0)", "if (cross < 0)"), "homography: collinear corners accepted")
mut("R08", R, ("out->corner_q16[k][0] = sat32(cx0 + (int64_t)dx * EITS_DECODE_PLATE_CORNER_SCALE);", "out->corner_q16[k][0] = sat32(cx0 + (int64_t)dx * 4);"), "plate: x offsets scaled by 4")
mut("R09", R, ("(len <= 23u ? EITS_P10_OCR_FLAG_FITS_EVENT : 0u)", "(len <= 24u ? EITS_P10_OCR_FLAG_FITS_EVENT : 0u)"), "OCR: 24 characters fit the event field")
mut("R10", R, ("out->readable = eits_sigmoid_q16(rd) >= EITS_Q16_ONE / 2 ? 1u : 0u;", "out->readable = eits_sigmoid_q16(rd) > EITS_Q16_ONE / 2 ? 1u : 0u;"), "plate: readability logit 0 is unreadable")
mut("R11", R, ("                ties &= ~bit;\n", ""), "OCR: tie flag not cleared by a later larger value")
mut("R12", R, ("if (area2 < (int64_t)2 * 16 * 1024 * 1024)", "if (area2 < 0)"), "homography: area limit removed")
mut("R13", R, ("if ((den < 0 ? -den : den) < (int64_t)8 * 1024 * 1024)", "if ((den < 0 ? -den : den) < 0)"), "homography: flat vertex limit removed")
mut("R14", R, ("out->valid = out->score_q16 >= EITS_DECODE_POLICY_SCORE_THRESHOLD_Q16 ? 1u : 0u;", "out->valid = out->score_q16 > EITS_DECODE_POLICY_SCORE_THRESHOLD_Q16 ? 1u : 0u;"), "plate: score == threshold invalid")
mut("R15", R, ("if (cx <= -(512 << 16) || cx >= (512 << 16) || cy <= -(512 << 16) || cy >= (512 << 16))", "if (cx <= -(511 << 16) || cx >= (511 << 16) || cy <= -(512 << 16) || cy >= (512 << 16))"), "homography: x range 511 px")
mut("R16", R, ("int64_t h = div_round((dx1 * sy - sx * dy1) * 65536, den);", "int64_t h = div_round((dx1 * sy - sx * dy1) * 65536, den) + 1;"), "homography: h off by one LSB")
mut("R17", R, ("int64_t f1 = f * 1024 + ((D0 + E0) >> 1);", "int64_t f1 = f * 1024;"), "homography: perspective-free half-pixel term of f missing")

# ------------------------------------------------------------------------------------------------ eits_decode_consts.h
C = "eits_decode_consts.h"
mut("C01", C, ("{ 5981249u,", "{ 5981250u,"), "vehicle objectness unit +1 LSB")
mut("C02", C, ("#define EITS_DECODE_LOG_CLAMP_HI_Q16                 393216", "#define EITS_DECODE_LOG_CLAMP_HI_Q16                 327680"), "clamp high 5.0")
mut("C03", C, ('"0123456789ABCDEFGHIJKLMNOPQRSTUVXYZ"', '"0123456789ABCDEFGHIJKLMNOPQRSTUXVYZ"'), "alphabet: V and X swapped")
mut("C04", C, ('{ "helmet", "no_helmet", "unverifiable" }', '{ "no_helmet", "helmet", "unverifiable" }'), "helmet class order")
mut("C05", C, ("#define EITS_DECODE_HEAD_CH_VIS                      12u", "#define EITS_DECODE_HEAD_CH_VIS                      11u"), "visibility channel 11")
mut("C06", C, ("#define EITS_DECODE_PLATE_STRIDE                     8u", "#define EITS_DECODE_PLATE_STRIDE                     4u"), "plate stride 4")
mut("C07", C, ("#define EITS_DECODE_NMS_IOU_Q16                      32768", "#define EITS_DECODE_NMS_IOU_Q16                      32769"), "NMS IoU 1/2 + 1 LSB")
mut("C08", C, ("#define EITS_DECODE_OCR_BLANK                        35u", "#define EITS_DECODE_OCR_BLANK                        34u"), "OCR blank 34")
mut("C09", C, ("#define EITS_DECODE_POLICY_SCORE_THRESHOLD_Q16       32768", "#define EITS_DECODE_POLICY_SCORE_THRESHOLD_Q16       32769"), "policy threshold 1/2 + 1 LSB")
mut("C10", C, ("#define EITS_DECODE_PLATE_CORNER_SCALE               8u", "#define EITS_DECODE_PLATE_CORNER_SCALE               7u"), "plate corner scale 7")

AUTHOR_TARGETS = {
    "eits_head.c": ["host-fw3-head", "host-fw3-headasm"],
    "eits_p10_headasm.c": ["host-fw3-headasm"],
    "eits_decode.c": ["host-fw3-decode", "host-fw3-headasm"],
    "eits_p10_roi.c": ["host-fw3-roi"],
    "eits_decode_consts.h": ["host-fw3-consts", "host-fw3-decode", "host-fw3-roi"],
}
MINE_STAGES = {
    "eits_head.c": "head,headasm",
    "eits_p10_headasm.c": "headasm",
    "eits_decode.c": "decode,decode_bus",
    "eits_p10_roi.c": "roi,roi_bus",
    "eits_decode_consts.h": "consts,decode,roi",
}


def build_tree(wd, fname, edits):
    root = os.path.join(wd, "SoC_Camera_AI_FPGA")
    fw = os.path.join(root, "firmware", "target", "ae350_smoke")
    os.makedirs(os.path.join(root, "firmware", "target"))
    shutil.copytree(AE, fw)
    os.symlink(os.path.join(FPGA, "Verification"), os.path.join(root, "Verification"))
    os.symlink(os.path.join(FPGA, "src"), os.path.join(root, "src"))
    os.symlink(os.path.join(FPGA, "firmware", "SHA256SUMS.txt"), os.path.join(root, "firmware", "SHA256SUMS.txt"))
    path = os.path.join(fw, "src", fname)
    with open(path) as f:
        text = f.read()
    for old, new in edits:
        n = text.count(old)
        if n != 1:
            raise RuntimeError("pattern matches %d times in %s: %r" % (n, fname, old[:70]))
        text = text.replace(old, new)
    with open(path, "w") as f:
        f.write(text)
    return fw


def run(cmd, cwd, log, timeout, env=None):
    t0 = time.time()
    with open(log, "w") as lf:
        try:
            p = subprocess.run(cmd, cwd=cwd, stdout=lf, stderr=subprocess.STDOUT, timeout=timeout, env=env)
            rc = p.returncode
        except subprocess.TimeoutExpired:
            rc = 124
            lf.write("\nTIMEOUT after %ds\n" % timeout)
    return rc, time.time() - t0


def first_fail(log):
    try:
        lines = open(log, errors="replace").read().splitlines()
    except IOError:
        return ""
    for pat in (r"STAGE \S+ FAIL", r"FAIL ", r"FAIL", r"Error", r"error:", r"Assertion", r"ERROR: AddressSanitizer", r"runtime error", r"Segmentation|Abort|TIMEOUT"):
        for ln in lines:
            if re.search(pat, ln):
                return ln.strip()[:170]
    return lines[-1].strip()[:170] if lines else ""


def run_mutant(mt, a):
    mid, fname, edits, desc, equiv = mt
    wd = os.path.join(a.work, mid)
    if os.path.isdir(wd):
        shutil.rmtree(wd)
    os.makedirs(wd)
    res = dict(id=mid, file=fname, desc=desc, equivalent=equiv)
    try:
        fw = build_tree(wd, fname, edits)
    except Exception as e:                                       # pragma: no cover
        res.update(status="BAD-PATTERN", detail=str(e))
        return res
    # ---- author's tests
    if not a.no_author:
        h = os.path.join(wd, "h")
        os.makedirs(h)
        shutil.copytree(os.path.join(a.author_vec, "fw3"), os.path.join(h, "fw3"))
        cmd = ["make", "-o", "host-fw3-gen"] + AUTHOR_TARGETS[fname] + ["BUILD=" + os.path.join(wd, "b"), "HOSTDIR=" + h, "SCRATCH=" + os.path.join(wd, "s")]
        alog = os.path.join(wd, "author.log")
        rc, dt = run(cmd, fw, alog, a.timeout)
        res["author_rc"], res["author_s"] = rc, round(dt, 1)
        res["author_detail"] = first_fail(alog) if rc else ""
        txt = open(alog, errors="replace").read()
        res["author_invalid"] = bool(rc and re.search(r"error: |Error 1", txt) and not re.search(r"FAIL|failed|Assertion|runtime error|AddressSanitizer", txt))
        shutil.rmtree(h, ignore_errors=True)
    # ---- my suite
    if not a.no_mine:
        mine = os.path.join(wd, "mine")
        os.makedirs(mine)
        os.symlink(a.vec, os.path.join(mine, "vec"))
        env = dict(os.environ, FW3_SRC=os.path.join(fw, "src"), FW3_ONLY=MINE_STAGES[fname], FW3_STOP="1")
        mlog = os.path.join(wd, "mine.log")
        rc, dt = run([os.path.join(HERE, "run_fw3_tests.sh"), mine], HERE, mlog, a.timeout, env)
        res["mine_rc"], res["mine_s"] = rc, round(dt, 1)
        res["mine_detail"] = first_fail(mlog) if rc else ""
        txt = open(mlog, errors="replace").read()
        res["mine_invalid"] = bool(rc and "error:" in txt and "STAGE" not in txt)
        shutil.rmtree(os.path.join(mine, "bin"), ignore_errors=True)
        shutil.rmtree(os.path.join(mine, "obj"), ignore_errors=True)
    shutil.rmtree(os.path.join(wd, "SoC_Camera_AI_FPGA"), ignore_errors=True)
    shutil.rmtree(os.path.join(wd, "b"), ignore_errors=True)
    res["status"] = "done"
    return res


def verdict(res, who):
    if res.get(who + "_rc") is None:
        return "-"
    if res.get(who + "_invalid"):
        return "INVALID"
    return "killed" if res[who + "_rc"] != 0 else "SURVIVED"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--work", required=False)
    ap.add_argument("--vec")
    ap.add_argument("--author-vec")
    ap.add_argument("--jobs", type=int, default=3)
    ap.add_argument("--only", default="")
    ap.add_argument("--timeout", type=int, default=1500)
    ap.add_argument("--list", action="store_true")
    ap.add_argument("--no-author", action="store_true")
    ap.add_argument("--no-mine", action="store_true")
    a = ap.parse_args()
    if a.list:
        for mid, f, e, d, q in M:
            print("%s %-22s %s%s" % (mid, f, d, "  [equivalent]" if q else ""))
        print("%d mutants" % len(M))
        return 0
    if not (a.work and a.vec and (a.author_vec or a.no_author)):
        ap.error("--work, --vec and --author-vec are required")
    os.makedirs(a.work, exist_ok=True)
    sel = [m for m in M if not a.only or m[0] in a.only.split(",")]
    results = []
    with concurrent.futures.ThreadPoolExecutor(max_workers=a.jobs) as ex:
        futs = {ex.submit(run_mutant, m, a): m for m in sel}
        for fut in concurrent.futures.as_completed(futs):
            r = fut.result()
            results.append(r)
            print("%-4s %-22s author=%-8s mine=%-8s %s" % (r["id"], r["file"], verdict(r, "author"), verdict(r, "mine"), r["desc"]), flush=True)
            sys.stdout.flush()
    results.sort(key=lambda r: r["id"])
    with open(os.path.join(a.work, "results.json"), "w") as f:
        json.dump(results, f, indent=1)
    n = len(results)
    inv = sum(1 for r in results if verdict(r, "author") == "INVALID" or verdict(r, "mine") == "INVALID")
    ak = sum(1 for r in results if verdict(r, "author") == "killed")
    mk = sum(1 for r in results if verdict(r, "mine") == "killed")
    both = sum(1 for r in results if verdict(r, "author") == "killed" and verdict(r, "mine") == "killed")
    sa = [r for r in results if verdict(r, "author") == "SURVIVED"]
    sm = [r for r in results if verdict(r, "mine") == "SURVIVED"]
    print("FW3-MUTANTS: %d mutants, %d invalid | author killed %d, survived %d | mine killed %d, survived %d | both killed %d"
          % (n, inv, ak, len(sa), mk, len(sm), both))
    for r in sa:
        print("  author survivor %s (%s): %s%s" % (r["id"], r["file"], r["desc"], "  [mine: %s]" % verdict(r, "mine")))
    for r in sm:
        print("  my survivor %s (%s): %s%s" % (r["id"], r["file"], r["desc"], "  [author: %s]" % verdict(r, "author")))
    return 0


if __name__ == "__main__":
    sys.exit(main())
