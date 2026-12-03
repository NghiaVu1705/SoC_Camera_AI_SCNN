#!/usr/bin/env python3
"""check_regs.py - drift detector between hardware/fpga/soc/ENGINE_CSR_V0.md and
src/eits_regs.h (+ the geometry in src/eits_golden.h).

The markdown says: "every change must be made in the RTL, the testbench and the
firmware at the same time". This script re-reads the markdown tables and checks,
against the values the C compiler computes from the firmware headers:

  * block base addresses (ENGINE E800, SYS E801, UART2) and the ID / VERSION values;
  * every register offset of the ENGINE and SYS tables, first / last word of every
    window, and the RESULT sub-layout (ACC, RQ8, SCALED32, FLAGS_A/B, reserved);
  * the window addressing formulas (SRC vector = pix*4+blk, WEIGHT, RESULT) at
    hand-derived spot addresses;
  * the bit position of every documented field of every register;
  * the FAULT_INFO cause codes (section 4) and the CAPS geometry (N_PE, K_MAX, PIX_MAX).

With --cam-md the same is done for hardware/fpga/soc/CAM_CSR_V1.md (CAM slot 0xE802_0000):
slot base and size, register offsets, the BUF window (first word, k range, formula), every
bit field of CTRL / STATUS / MEAS / CAP_DIM, the POWER_STATE values, the ID, the image
geometry (160 x 90, decimation 8, 1280 x 720 sensor mode, 14 400 stored pixels).

Any field or register present in the markdown but not covered here fails the check
("unmapped"), so a new register cannot slip in unnoticed. Known inconsistencies in
the markdown itself are reported as DOC-WARN (they do not fail the check).
"""
import sys
sys.dont_write_bytecode = True

import argparse
import hashlib
import os
import re
import subprocess

# ---------------------------------------------------------------- doc parsing ----


def norm(s):
    return s.replace("−", "-").replace("…", "...")


def sections(lines):
    """-> {section number: (first line, last line)} for '## N. ...' headings."""
    heads = [(i, re.match(r"^## (\d+)\.", ln).group(1)) for i, ln in enumerate(lines) if re.match(r"^## \d+\.", ln)]
    out = {}
    for k, (i, n) in enumerate(heads):
        out[n] = (i, heads[k + 1][0] if k + 1 < len(heads) else len(lines))
    return out


def rows(lines, lo, hi):
    res = []
    for ln in lines[lo:hi]:
        if not ln.startswith("|"):
            continue
        cells = [c.strip() for c in ln.strip().strip("|").split("|")]
        if all(set(c) <= set("-: ") for c in cells):
            continue
        res.append(cells)
    return res


def offsets(cell):
    """'0x100...0x12C' -> (0x100, 0x12C); '0x024' -> (0x24, None); '+0x78, +0x7C' -> two singles."""
    cell = norm(cell)
    vals = [int(x, 16) for x in re.findall(r"0x([0-9A-Fa-f]+)", cell)]
    if "..." in cell and len(vals) == 2:
        return [(vals[0], vals[1])]
    return [(v, None) for v in vals]


def fields(cell):
    """'[3:0] N_PIX-1 (0..7) . [6:4] ...' -> [(hi, lo, text)] split on the middle dot."""
    out = []
    for part in norm(cell).split("·"):
        m = re.search(r"\[(\d+)(?::(\d+))?\]\s*(.*?)\s*$", part)
        if m:
            hi = int(m.group(1))
            lo = int(m.group(2)) if m.group(2) is not None else hi
            out.append((hi, lo, m.group(3)))
    return out


def mask_span(mask):
    if mask == 0:
        return None
    lo = (mask & -mask).bit_length() - 1
    hi = mask.bit_length() - 1
    if mask != ((1 << (hi - lo + 1)) - 1) << lo:
        return None                                  # not a contiguous field
    return hi, lo


# ------------------------------------------------------------------- the checks ----

# register name in the markdown -> firmware macro (offset)
ENG_REGS = {"ID": "EITS_ENG_ID", "CTRL": "EITS_ENG_CTRL", "STATUS": "EITS_ENG_STATUS",
            "IRQ_STATUS": "EITS_ENG_IRQ_STATUS", "JOB_DESC": "EITS_ENG_JOB_DESC",
            "JOB_SUBMIT": "EITS_ENG_JOB_SUBMIT", "JOB_DONE_ID": "EITS_ENG_JOB_DONE_ID",
            "FAULT_INFO": "EITS_ENG_FAULT_INFO", "CYCLES": "EITS_ENG_CYCLES", "VERSION": "EITS_ENG_VERSION",
            "CAPS": "EITS_ENG_CAPS", "CLK_INFO": "EITS_ENG_CLK_INFO", "CYCLE_CNT": "EITS_ENG_CYCLE_CNT",
            "ST_CFG": "EITS_ENG_ST_CFG", "ST_STATUS": "EITS_ENG_ST_STATUS"}
ENG_WINDOWS = {   # name -> (first word expr, last word expr)
    "BIAS": ("EITS_ENG_BIAS(0)", "EITS_ENG_BIAS(11)"),
    "RQ_M": ("EITS_ENG_RQ_M(0)", "EITS_ENG_RQ_M(11)"),
    "RQ_SH": ("EITS_ENG_RQ_SH(0)", "EITS_ENG_RQ_SH(11)"),
    "SRC": ("EITS_ENG_SRC(0, 0)", "EITS_ENG_SRC(31, 3)"),
    "WEIGHT": ("EITS_ENG_WEIGHT(0, 0, 0)", "EITS_ENG_WEIGHT(3, 11, 3)"),
    "RESULT": ("EITS_ENG_RESULT_PIX(0)", "(EITS_ENG_RESULT_PIX(7) + EITS_RES_RSVD_7C)"),
}
SYS_REGS = {"ID": "EITS_SYS_ID", "BUILD": "EITS_SYS_BUILD", "CLK_INFO": "EITS_SYS_CLK_INFO",
            "STATUS": "EITS_SYS_STATUS", "SCRATCH0": "EITS_SYS_SCRATCH0", "SCRATCH1": "EITS_SYS_SCRATCH1",
            "LED": "EITS_SYS_LED", "UPTIME": "EITS_SYS_UPTIME", "FEATURES": "EITS_SYS_FEATURES"}
# RESULT sub-layout: markdown name -> (first, last) macro expressions (offset inside the 0x80 block)
RES_LAYOUT = {"ACC": ("EITS_RES_ACC(0)", "EITS_RES_ACC(11)"),
              "RQ8": ("EITS_RES_RQ8(0)", "EITS_RES_RQ8(2)"),
              "SCALED32": ("EITS_RES_SCALED32(0)", "EITS_RES_SCALED32(11)"),
              "FLAGS_A": ("EITS_RES_FLAGS_A", None), "FLAGS_B": ("EITS_RES_FLAGS_B", None)}

# (block, register, doc field text prefix) -> mask macro. Single-bit flags use the flag macro itself.
FIELD_MAP = [
    ("ENG", "CTRL", "ENABLE", "EITS_ENG_CTRL_ENABLE"),
    ("ENG", "CTRL", "SOFT_RESET", "EITS_ENG_CTRL_SOFT_RESET"),
    ("ENG", "CTRL", "IRQ_EN", "EITS_ENG_CTRL_IRQ_EN"),
    ("ENG", "STATUS", "BUSY", "EITS_ENG_STATUS_BUSY"),
    ("ENG", "STATUS", "QUIESCENT", "EITS_ENG_STATUS_QUIESCENT"),
    ("ENG", "STATUS", "PSUM_OWNED", "EITS_ENG_STATUS_PSUM_OWNED"),
    ("ENG", "STATUS", "WEIGHT_OWNED", "EITS_ENG_STATUS_WEIGHT_OWNED"),
    ("ENG", "STATUS", "TEMPORAL_CLOSED", "EITS_ENG_STATUS_TEMPORAL_CLOSED"),
    ("ENG", "STATUS", "GUARD_FAILED", "EITS_ENG_STATUS_GUARD_FAILED"),
    ("ENG", "STATUS", "ENABLED", "EITS_ENG_STATUS_ENABLED"),
    ("ENG", "STATUS", "DONE", "EITS_ENG_STATUS_DONE"),
    ("ENG", "IRQ_STATUS", "JOB_DONE", "EITS_ENG_IRQ_STATUS_JOB_DONE"),
    ("ENG", "IRQ_STATUS", "FAULT", "EITS_ENG_IRQ_STATUS_FAULT"),
    ("ENG", "JOB_DESC", "địa chỉ descriptor", "EITS_ENG_JOB_DESC_ADDR_MASK"),
    ("ENG", "FAULT_INFO", "nguyên nhân", "EITS_ENG_FAULT_INFO_CAUSE_MASK"),
    ("ENG", "FAULT_INFO", "nguồn", "EITS_ENG_FAULT_INFO_SOURCE_MASK"),
    ("ENG", "FAULT_INFO", "khe", "EITS_ENG_FAULT_INFO_SLOT_MASK"),
    ("ENG", "FAULT_INFO", "loại", "EITS_ENG_FAULT_INFO_KIND_MASK"),
    ("ENG", "CAPS", "SELFTEST_SLICE", "EITS_ENG_CAPS_SELFTEST_SLICE"),
    ("ENG", "CAPS", "DMA_SEQ", "EITS_ENG_CAPS_DMA_SEQ"),
    ("ENG", "CAPS", "FULL_GRAPH", "EITS_ENG_CAPS_FULL_GRAPH"),
    ("ENG", "CAPS", "N_PE", "EITS_ENG_CAPS_N_PE_MASK"),
    ("ENG", "CAPS", "K_MAX", "EITS_ENG_CAPS_K_MAX_MASK"),
    ("ENG", "CAPS", "PIX_MAX", "EITS_ENG_CAPS_PIX_MAX_MASK"),
    ("ENG", "CLK_INFO", "tần số clk_neural", "EITS_ENG_CLK_INFO_MHZ_MASK"),
    ("ENG", "ST_CFG", "N_PIX-1", "EITS_ENG_ST_CFG_NPIX_M1_MASK"),
    ("ENG", "ST_CFG", "K_BLOCKS-1", "EITS_ENG_ST_CFG_KBLK_M1_MASK"),
    ("ENG", "ST_CFG", "RELU_ALL", "EITS_ENG_ST_CFG_RELU_ALL"),
    ("ENG", "ST_CFG", "SKIP_RQ", "EITS_ENG_ST_CFG_SKIP_RQ"),
    ("ENG", "ST_STATUS", "done", "EITS_ENG_ST_STATUS_DONE"),
    ("ENG", "ST_STATUS", "mac_err_any", "EITS_ENG_ST_STATUS_MAC_ERR_ANY"),
    ("ENG", "ST_STATUS", "rq_err_any", "EITS_ENG_ST_STATUS_RQ_ERR_ANY"),
    ("ENG", "ST_STATUS", "cfg_error", "EITS_ENG_ST_STATUS_CFG_ERROR"),
    ("ENG", "ST_STATUS", "pix_done", "EITS_ENG_ST_STATUS_PIX_DONE_MASK"),
    ("SYS", "CLK_INFO", "MHz clk_neural", "EITS_SYS_CLK_INFO_NEURAL_MASK"),
    ("SYS", "CLK_INFO", "MHz AHB/APB", "EITS_SYS_CLK_INFO_AHB_MASK"),
    ("SYS", "STATUS", "PLL AE350 lock", "EITS_SYS_STATUS_PLL_AE350_LOCK"),
    ("SYS", "STATUS", "PLL neural lock", "EITS_SYS_STATUS_PLL_NEURAL_LOCK"),
    ("SYS", "STATUS", "DDR calib", "EITS_SYS_STATUS_DDR_CALIB"),
    ("SYS", "STATUS", "camera sống", "EITS_SYS_STATUS_CAMERA_ALIVE"),
    ("SYS", "LED", "giá trị LED", "EITS_SYS_LED_VALUE_MASK"),
    ("SYS", "LED", "cho phép ghi đè", "EITS_SYS_LED_OVERRIDE"),
    ("SYS", "FEATURES", "engine slice", "EITS_SYS_FEATURES_ENGINE_SLICE"),
    ("SYS", "FEATURES", "DDR3", "EITS_SYS_FEATURES_DDR3"),
    ("SYS", "FEATURES", "camera", "EITS_SYS_FEATURES_CAMERA"),
    ("SYS", "FEATURES", "HDMI", "EITS_SYS_FEATURES_HDMI"),
]
# RESULT flag fields (markdown text of the FLAGS_A / FLAGS_B rows)
FLAG_FIELDS = [("FLAGS_A", "mac_error", 0, 11), ("FLAGS_A", "rq_error", 16, 27), ("FLAGS_B", "scaled32_error", 0, 11)]
FAULT_CODES = [("MAC array", "EITS_FAULT_MAC_COHERENCE"), ("RQ array", "EITS_FAULT_RQ_COHERENCE"),
               ("cấu hình sai", "EITS_FAULT_CFG"), ("quá thời gian", "EITS_FAULT_TIMEOUT"),
               ("nộp job khi đang BUSY", "EITS_FAULT_SUBMIT_BUSY")]


# CAM_CSR_V1.md: register name -> macro of its offset
CAM_REGS = {"ID": "EITS_CAM_ID", "CTRL": "EITS_CAM_CTRL", "STATUS": "EITS_CAM_STATUS",
            "FRAME_CNT": "EITS_CAM_FRAME_CNT", "MEAS": "EITS_CAM_MEAS", "CAP_SUM": "EITS_CAM_CAP_SUM",
            "CAP_DIM": "EITS_CAM_CAP_DIM", "PCLK_KHZ": "EITS_CAM_PCLK_KHZ", "CAP_COUNT": "EITS_CAM_CAP_COUNT"}
# (register, doc field text prefix) -> shifted mask macro
CAM_FIELD_MAP = [
    ("CTRL", "CAM_EN", "EITS_CAM_CTRL_CAM_EN"),
    ("CTRL", "ARM", "EITS_CAM_CTRL_ARM"),
    ("CTRL", "RESTART", "EITS_CAM_CTRL_RESTART"),
    ("STATUS", "CFG_DONE", "EITS_CAM_STATUS_CFG_DONE"),
    ("STATUS", "CFG_ERROR", "EITS_CAM_STATUS_CFG_ERROR"),
    ("STATUS", "POWER_STATE", "EITS_CAM_STATUS_POWER_STATE_MASK"),
    ("STATUS", "PCLK_ALIVE", "EITS_CAM_STATUS_PCLK_ALIVE"),
    ("STATUS", "VSYNC_SEEN", "EITS_CAM_STATUS_VSYNC_SEEN"),
    ("STATUS", "CAP_BUSY", "EITS_CAM_STATUS_CAP_BUSY"),
    ("STATUS", "CAP_DONE", "EITS_CAM_STATUS_CAP_DONE"),
    ("MEAS", "số điểm ảnh lớn nhất", "EITS_CAM_MEAS_MAXPIX_MASK"),
    ("MEAS", "số dòng", "EITS_CAM_MEAS_LINES_MASK"),
    ("CAP_DIM", "= 160", "EITS_CAM_CAP_DIM_W_MASK"),
    ("CAP_DIM", "= 90", "EITS_CAM_CAP_DIM_H_MASK"),
]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--header", required=True)
    ap.add_argument("--md", required=True)
    ap.add_argument("--cam-md", help="hardware/fpga/soc/CAM_CSR_V1.md (optional)")
    ap.add_argument("--workdir", required=True)
    ap.add_argument("--cc", default="cc")
    ap.add_argument("--inc", action="append", default=[])
    args = ap.parse_args()

    with open(args.md, encoding="utf-8") as f:
        text = f.read()
    lines = text.splitlines()
    print("CHECK-REGS: doc %s sha256=%s" % (args.md, hashlib.sha256(text.encode("utf-8")).hexdigest()[:16]))
    sec = sections(lines)
    for n in ("1", "2", "3", "4"):
        if n not in sec:
            print("CHECK-REGS: FAIL section %s missing in the markdown" % n)
            return 1

    checks = []          # (label, expected value from the doc, C expression)
    warns = []
    errors = []

    def expect(label, doc_val, expr):
        checks.append((label, doc_val, expr))

    # ---- section 1: bases ----
    s1 = "\n".join(lines[sec["1"][0]:sec["1"][1]])
    if not re.search(r"`E800`\s*ENGINE", s1) or not re.search(r"`E801`\s*SYS", s1):
        errors.append("section 1 no longer says E800 = ENGINE and E801 = SYS")
    expect("EXTS base (0xE800_0000)", 0xE8000000 if "0xE800_0000" in s1 else None, "AE350_EXTS_BASE")
    expect("ENGINE base = slot E800", 0xE8000000, "EITS_ENGINE_BASE")
    expect("SYS base = slot E801", 0xE8010000, "EITS_SYS_BASE")
    m = re.search(r"\|\s*UART2\s*\|\s*`0x([0-9A-Fa-f_]+)`", s1)
    expect("UART2 base", int(m.group(1).replace("_", ""), 16) if m else None, "AE350_UART2_BASE")
    m = re.search(r"slot\s+(\d+)\s*KiB", s1)
    expect("EXTS slot size (KiB)", int(m.group(1)) * 1024 if m else None, "AE350_EXTS_SLOT_SIZE")

    # ---- section 2: ENGINE ----
    eng = rows(lines, *sec["2"])
    eng_regs, eng_win, res_rows = {}, {}, {}
    for cells in eng:
        if len(cells) < 2:
            continue
        key = re.match(r"^[A-Z_0-9]+", cells[1].replace("**", ""))
        if cells[0].startswith("+0x"):
            if key:
                res_rows[key.group(0)] = cells
            elif "dành riêng" in cells[1] or "dành riêng" in cells[1]:
                res_rows.setdefault("RSVD", []).append(cells)
            continue
        if not re.match(r"^0x", cells[0]) or not key:
            continue
        name = key.group(0)
        offs = offsets(cells[0])
        if name in ENG_WINDOWS or "..." in norm(cells[0]):
            eng_win[name] = (offs[0][0], offs[0][1], cells)
        else:
            eng_regs[name] = (offs[0][0], cells)

    for name, macro in ENG_REGS.items():
        if name not in eng_regs:
            errors.append("ENGINE register %s not found in the markdown" % name)
            continue
        expect("ENGINE %s offset" % name, eng_regs[name][0], macro)
    for name in eng_regs:
        if name not in ENG_REGS:
            errors.append("ENGINE register %s is in the markdown but unmapped in check_regs.py" % name)
    for name, (first, last) in ENG_WINDOWS.items():
        if name not in eng_win:
            errors.append("ENGINE window %s not found in the markdown" % name)
            continue
        doc_first, doc_last, _ = eng_win[name]
        expect("ENGINE %s first word" % name, doc_first, first)
        # the markdown formulas below give the true last word; the label may disagree (WEIGHT)
        formula_last = {"BIAS": 0x100 + 4 * 11, "RQ_M": 0x140 + 4 * 11, "RQ_SH": 0x180 + 4 * 11,
                        "SRC": 0x200 + 16 * 31 + 4 * 3, "WEIGHT": 0x400 + 0xC0 * 3 + 0x10 * 11 + 4 * 3,
                        "RESULT": 0x800 + 0x80 * 7 + 0x7C}[name]
        if doc_last != formula_last:
            warns.append("ENGINE_CSR_V0.md labels %s as 0x%03X...0x%03X but its own formula/size gives last word 0x%03X; "
                         "firmware follows the formula" % (name, doc_first, doc_last, formula_last))
        expect("ENGINE %s last word (from the doc formula)" % name, formula_last, last)
    for name in eng_win:
        if name not in ENG_WINDOWS:
            errors.append("ENGINE window %s is in the markdown but unmapped" % name)

    # formulas at hand-derived spot addresses (markdown section 2 text)
    expect("SRC vector v = pix*4 + blk  (pix 3, blk 1 -> 13)", 13, "EITS_ENG_SRC_VEC(3, 1)")
    expect("SRC word address  0x200 + 16*13 + 4*2", 0x200 + 16 * 13 + 4 * 2, "EITS_ENG_SRC(EITS_ENG_SRC_VEC(3, 1), 2)")
    expect("WEIGHT 0x400 + 0xC0*2 + 0x10*5 + 4*3", 0x400 + 0xC0 * 2 + 0x10 * 5 + 4 * 3, "EITS_ENG_WEIGHT(2, 5, 3)")
    expect("RESULT pixel 5 base 0x800 + 0x80*5", 0x800 + 0x80 * 5, "EITS_ENG_RESULT_PIX(5)")

    # RESULT sub-layout
    for name, (first, last) in RES_LAYOUT.items():
        if name not in res_rows:
            errors.append("RESULT field %s not found in the markdown" % name)
            continue
        offs = offsets(res_rows[name][0])
        expect("RESULT %s first offset" % name, offs[0][0], first)
        if last is not None:
            expect("RESULT %s last offset" % name, offs[0][1], last)
    rsvd_cells = res_rows.get("RSVD", [])
    rsvd_offs = sorted(o[0] for c in rsvd_cells for o in offsets(c[0]))
    if rsvd_offs != [0x3C, 0x78, 0x7C]:
        errors.append("RESULT reserved words in the markdown are %s, expected [0x3C, 0x78, 0x7C]" % [hex(o) for o in rsvd_offs])
    expect("RESULT reserved word +0x3C", 0x3C, "EITS_RES_RSVD_3C")
    expect("RESULT reserved word +0x78", 0x78, "EITS_RES_RSVD_78")
    expect("RESULT reserved word +0x7C", 0x7C, "EITS_RES_RSVD_7C")
    for reg, token, lo, hi in FLAG_FIELDS:
        cell = " ".join(res_rows[reg][1:]) if reg in res_rows else ""
        got = [(h, l) for h, l, t in fields(cell) if t.startswith(token)]
        if got != [(hi, lo)]:
            errors.append("RESULT %s field %s: markdown gives %s, expected [%d:%d]" % (reg, token, got, hi, lo))

    # ---- section 3: SYS ----
    sysrows = {}
    for cells in rows(lines, *sec["3"]):
        if len(cells) >= 2 and re.match(r"^0x", cells[0]):
            sysrows[re.match(r"^[A-Z_0-9]+", cells[1]).group(0)] = (offsets(cells[0])[0][0], cells)
    for name, macro in SYS_REGS.items():
        if name not in sysrows:
            errors.append("SYS register %s not found in the markdown" % name)
            continue
        expect("SYS %s offset" % name, sysrows[name][0], macro)
    for name in sysrows:
        if name not in SYS_REGS:
            errors.append("SYS register %s is in the markdown but unmapped" % name)

    # ---- field bit positions ----
    seen = set()
    for blk, reg, token, macro in FIELD_MAP:
        table = eng_regs if blk == "ENG" else sysrows
        if reg not in table:
            errors.append("%s %s: register missing in the markdown" % (blk, reg))
            continue
        cells = table[reg][1]
        fl = fields(" ".join(cells[3:]))
        found = [(h, l) for h, l, t in fl if norm(t).startswith(norm(token))]
        seen.update((blk, reg, h, l) for h, l, t in fl if norm(t).startswith(norm(token)))
        if len(found) != 1:
            errors.append("%s %s: field '%s' found %d times in the markdown" % (blk, reg, token, len(found)))
            continue
        hi, lo = found[0]
        expect("%s %s.%s mask = bits [%d:%d]" % (blk, reg, token, hi, lo), ((1 << (hi - lo + 1)) - 1) << lo, macro)
    # every [hi:lo] field of those registers must have been mapped
    for blk, table in (("ENG", eng_regs), ("SYS", sysrows)):
        for reg, (_, cells) in table.items():
            for h, l, t in fields(" ".join(cells[3:])):
                if reg in {r for b, r, _, _ in FIELD_MAP if b == blk} and (blk, reg, h, l) not in seen:
                    errors.append("%s %s: field [%d:%d] '%s' is in the markdown but unmapped" % (blk, reg, h, l, t))

    # ---- constants: IDs, VERSION, CAPS geometry ----
    def hexval(blk_table, reg):
        m = re.search(r"`0x([0-9A-Fa-f_]+)`", " ".join(blk_table[reg][1][3:]))
        return int(m.group(1).replace("_", ""), 16) if m else None

    expect("ENGINE ID value", hexval(eng_regs, "ID"), "EITS_ENG_ID_VALUE")
    expect("ENGINE VERSION (V0)", hexval(eng_regs, "VERSION"), "EITS_ENG_VERSION_V0")
    expect("SYS ID value", hexval(sysrows, "ID"), "EITS_SYS_ID_VALUE")
    caps_cell = " ".join(eng_regs["CAPS"][1][3:])
    for tok, macro in (("N_PE", "EITS_N_PE"), ("K_MAX", "EITS_K_MAX"), ("PIX_MAX", "EITS_PIX_MAX")):
        m = re.search(tok + r"=(\d+)", caps_cell)
        expect("CAPS %s geometry" % tok, int(m.group(1)) if m else None, macro)
    m = re.search(r"(\d+)\s*(?:vector|vect)", " ".join(eng_win["SRC"][2]))
    expect("SRC vector count", int(m.group(1)) if m else None, "(EITS_PIX_MAX * 4u)")
    m = re.search(r"AHB/APB \((\d+)\)", " ".join(sysrows["CLK_INFO"][1]))
    expect("SYS CLK_INFO AHB/APB MHz", int(m.group(1)) if m else None, "EITS_SYS_AHB_MHZ")

    # ---- section 4: fault codes ----
    f_rows = [c for c in rows(lines, *sec["4"]) if len(c) >= 2 and re.match(r"^0x", c[0])]
    for token, macro in FAULT_CODES:
        hit = [int(c[0], 16) for c in f_rows if token in c[1]]
        expect("FAULT cause '%s'" % token, hit[0] if len(hit) == 1 else None, macro)
    if len([c for c in f_rows if int(c[0], 16) != 0]) != len(FAULT_CODES):
        errors.append("section 4 lists %d non-zero causes, check_regs.py maps %d"
                      % (len([c for c in f_rows if int(c[0], 16) != 0]), len(FAULT_CODES)))

    # ---- CAM_CSR_V1.md ----
    if args.cam_md:
        with open(args.cam_md, encoding="utf-8") as f:
            ctext = f.read()
        clines = ctext.splitlines()
        print("CHECK-REGS: doc %s sha256=%s" % (args.cam_md, hashlib.sha256(ctext.encode("utf-8")).hexdigest()[:16]))
        m = re.search(r"Slot `0x([0-9A-Fa-f_]+)` \((\d+) KiB\)", ctext)
        expect("CAM slot base", int(m.group(1).replace("_", ""), 16) if m else None, "EITS_CAM_BASE")
        expect("CAM slot size", int(m.group(2)) * 1024 if m else None, "AE350_EXTS_SLOT_SIZE")

        cam_regs = {}
        for cells in rows(clines, 0, len(clines)):
            if len(cells) >= 4 and re.match(r"^0x", cells[0]):
                cam_regs[re.match(r"^[A-Z_0-9]+", cells[1]).group(0)] = (offsets(cells[0]), cells)
        for name, macro in CAM_REGS.items():
            if name not in cam_regs:
                errors.append("CAM register %s not found in CAM_CSR_V1.md" % name)
                continue
            expect("CAM %s offset" % name, cam_regs[name][0][0][0], macro)
        for name in cam_regs:
            if name not in CAM_REGS and name != "BUF":
                errors.append("CAM register %s is in CAM_CSR_V1.md but unmapped in check_regs.py" % name)

        if "BUF" not in cam_regs:
            errors.append("CAM BUF window not found in CAM_CSR_V1.md")
        else:
            (first, last), bcells = cam_regs["BUF"][0][0], cam_regs["BUF"][1]
            btxt = norm(" ".join(bcells))
            expect("CAM BUF first word", first, "EITS_CAM_BUF_BASE")
            expect("CAM BUF(k) = 0x1000 + 4*k at k = 123", 0x1000 + 4 * 123, "EITS_CAM_BUF(123)")
            mk = re.search(r"k` = 0\.\.\.(\d+)", btxt)
            expect("CAM BUF words (k = 0..N)", int(mk.group(1)) + 1 if mk else None, "EITS_CAM_BUF_WORDS")
            expect("CAM BUF last valid word offset", (0x1000 + 4 * int(mk.group(1))) if mk else None,
                   "EITS_CAM_BUF(EITS_CAM_BUF_WORDS - 1)")
            if last is not None and last != 0x1000 + 4 * 8191:
                warns.append("CAM_CSR_V1.md BUF range ends at 0x%X (expected the 8192-word span 0x%X)" % (last, 0x1000 + 4 * 8191))

        cfields = set()
        for reg, token, macro in CAM_FIELD_MAP:
            if reg not in cam_regs:
                errors.append("CAM %s: register missing in the markdown" % reg)
                continue
            fl = fields(" ".join(cam_regs[reg][1][3:]))
            found = [(h, l) for h, l, t in fl if norm(t).startswith(norm(token))]
            cfields.update((reg, h, l) for h, l, t in fl if norm(t).startswith(norm(token)))
            if len(found) != 1:
                errors.append("CAM %s: field '%s' found %d times in the markdown" % (reg, token, len(found)))
                continue
            hi, lo = found[0]
            expect("CAM %s.%s mask = bits [%d:%d]" % (reg, token, hi, lo), ((1 << (hi - lo + 1)) - 1) << lo, macro)
        for reg in {r for r, _, _ in CAM_FIELD_MAP}:
            for h, l, t in fields(" ".join(cam_regs[reg][1][3:])) if reg in cam_regs else []:
                if (reg, h, l) not in cfields:
                    errors.append("CAM %s: field [%d:%d] '%s' is in the markdown but unmapped" % (reg, h, l, t))

        if "STATUS" in cam_regs:
            st_txt = " ".join(cam_regs["STATUS"][1])
            pw = dict((n, int(v)) for v, n in re.findall(r"(\d) (PWDN|RESET|SETTLE|RUN)\b", st_txt))
            for n in ("PWDN", "RESET", "SETTLE", "RUN"):
                expect("CAM POWER_STATE %s" % n, pw.get(n), "EITS_CAM_PWR_%s" % n)
        if "ID" in cam_regs:
            mi = re.search(r"`0x([0-9A-Fa-f_]+)`", " ".join(cam_regs["ID"][1][3:]))
            expect("CAM ID value", int(mi.group(1).replace("_", ""), 16) if mi else None, "EITS_CAM_ID_VALUE")
        mg = re.search(r"(\d+) × (\d+) điểm RGB565", ctext)
        expect("CAM image width", int(mg.group(1)) if mg else None, "EITS_CAM_W")
        expect("CAM image height", int(mg.group(2)) if mg else None, "EITS_CAM_H")
        ms = re.search(r"OV5640 (\d+) × (\d+)", ctext)
        expect("CAM sensor width", int(ms.group(1)) if ms else None, "EITS_CAM_SENSOR_W")
        expect("CAM sensor height", int(ms.group(2)) if ms else None, "EITS_CAM_SENSOR_H")
        md = re.search(r"lấy mỗi điểm thứ (\d+)", ctext)
        expect("CAM decimation", int(md.group(1)) if md else None, "EITS_CAM_DECIM")
        mc = re.search(r"\((\d+) (\d{3}) khi đủ khung (\d+) × (\d+)\)", ctext)
        expect("CAM full-frame pixel count", int(mc.group(1) + mc.group(2)) if mc else None, "EITS_CAM_PIXELS")
        if mc:
            expect("CAM full-frame sensor width (CAP_COUNT row)", int(mc.group(3)), "EITS_CAM_SENSOR_W")
            expect("CAM full-frame sensor height (CAP_COUNT row)", int(mc.group(4)), "EITS_CAM_SENSOR_H")

    # ---- evaluate every C expression with the real compiler ----
    os.makedirs(args.workdir, exist_ok=True)
    c_path = os.path.join(args.workdir, "regs_dump.c")
    exe = os.path.join(args.workdir, "regs_dump")
    with open(c_path, "w") as f:
        f.write('#include <stdio.h>\n#include "eits_regs.h"\n#include "eits_golden.h"\nint main(void)\n{\n')
        for i, (_, _, expr) in enumerate(checks):
            f.write('    printf("%d %%llu\\n", (unsigned long long)(%s));\n' % (i, expr))
        f.write("    return 0;\n}\n")
    cmd = [args.cc, "-std=c11", "-DHOST_TEST", "-w"] + ["-I" + d for d in args.inc] + [c_path, "-o", exe]
    subprocess.run(cmd, check=True)
    vals = {}
    for ln in subprocess.run([exe], check=True, stdout=subprocess.PIPE, universal_newlines=True).stdout.splitlines():
        i, v = ln.split()
        vals[int(i)] = int(v)

    bad = 0
    for i, (label, doc, expr) in enumerate(checks):
        got = vals[i]
        if doc is None:
            errors.append("%s: value not found in the markdown" % label)
        elif got != doc:
            bad += 1
            print("CHECK-REGS: MISMATCH %s: markdown=0x%X firmware(%s)=0x%X" % (label, doc, expr, got))
    # field masks must be contiguous (a typo like 0x0000_0F0F would still match a wrong doc span otherwise)
    for i, (label, doc, expr) in enumerate(checks):
        if "mask = bits" in label and mask_span(vals[i]) is None:
            errors.append("%s: firmware mask 0x%X is not a contiguous field" % (label, vals[i]))

    for w in warns:
        print("CHECK-REGS: DOC-WARN " + w)
    for e in errors:
        print("CHECK-REGS: FAIL " + e)
    ok = (bad == 0 and not errors)
    print("CHECK-REGS: %s (%d markdown-vs-firmware items compared, %d mismatches, %d doc warnings)"
          % ("PASS" if ok else "FAIL", len(checks), bad, len(warns)))
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
