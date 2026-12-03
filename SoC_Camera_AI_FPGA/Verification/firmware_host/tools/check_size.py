#!/usr/bin/env python3
"""check_size.py - layout / size sanity check of the built firmware image.

Checks (exit status 1 on any failure):
  * _start sits at the reset vector 0x80000000;
  * .text (code + .rodata, XIP in flash) + the .data load image fit easily in the
    64 KiB flash window of bsp/link.ld (limit used here: 50 %);
  * .data + .bss leave at least 8 KiB of the 64 KiB DLM for the stack;
  * the .bin is exactly the flash image: (.text + .data load image) bytes.
"""
import sys
sys.dont_write_bytecode = True

import argparse
import os
import subprocess

FLASH_BASE = 0x80000000
FLASH_SIZE = 64 * 1024
DLM_SIZE = 64 * 1024
MIN_STACK = 8 * 1024


def run(cmd):
    return subprocess.run(cmd, check=True, stdout=subprocess.PIPE, universal_newlines=True).stdout


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--elf", required=True)
    ap.add_argument("--bin", required=True)
    ap.add_argument("--nm", default="riscv64-elf-nm")
    ap.add_argument("--size", default="riscv64-elf-size")
    args = ap.parse_args()

    sec = {}
    for line in run([args.size, "-A", args.elf]).splitlines():
        parts = line.split()
        if len(parts) == 3 and parts[0].startswith("."):
            sec[parts[0]] = (int(parts[1]), int(parts[2]))
    sym = {}
    for line in run([args.nm, args.elf]).splitlines():
        parts = line.split()
        if len(parts) == 3:
            sym[parts[2]] = int(parts[0], 16)

    text = sec.get(".text", (0, 0))[0]
    data = sec.get(".data", (0, 0))[0]
    bss = sec.get(".bss", (0, 0))[0]
    stack_bottom = sym.get("_stack_bottom", 0)
    stack_top = sym.get("_stack_top", 0)
    stack = stack_top - stack_bottom
    binsz = os.path.getsize(args.bin)
    flash_image = (sym.get("_etext", FLASH_BASE) - FLASH_BASE) + data

    print("SIZE: .text+.rodata=%d B (%.1f %% of the %d KiB flash window)  .data=%d B  .bss=%d B"
          % (text, 100.0 * text / FLASH_SIZE, FLASH_SIZE // 1024, data, bss))
    print("SIZE: DLM used by .data+.bss=%d B of %d KiB, stack available=%d B (minimum %d B)"
          % (data + bss, DLM_SIZE // 1024, stack, MIN_STACK))
    print("SIZE: image .bin=%d B  _start=0x%08x  _stack_top=0x%08x" % (binsz, sym.get("_start", 0), stack_top))

    bad = []
    if sym.get("_start") != FLASH_BASE:
        bad.append("_start is not at the reset vector 0x80000000")
    if text + data > FLASH_SIZE // 2:
        bad.append(".text+.data image is above 50%% of the %d KiB flash window" % (FLASH_SIZE // 1024))
    if stack < MIN_STACK:
        bad.append("less than %d B of stack left in the DLM" % MIN_STACK)
    if data + bss + stack > DLM_SIZE:
        bad.append(".data+.bss+stack exceed the DLM")
    if binsz != flash_image:
        bad.append(".bin is %d B but the flash image is %d B" % (binsz, flash_image))
    if binsz % 4:
        bad.append(".bin size is not a multiple of 4")
    if bad:
        for b in bad:
            print("SIZE: FAIL " + b)
        return 1
    print("SIZE: PASS")
    return 0


if __name__ == "__main__":
    sys.exit(main())
