#!/usr/bin/env python3
"""pack_p10_flash.py — Deterministic 16 MiB SPI Flash packer & validator for EyeInTheSky (Tang Mega 138K Pro Dock).

Supports two modes:
  * p10 : Compressed bitstream @ 0x000000 (<= 6 MiB) + eits_ae350_p10.bin @ 0x600000 (<= 64 KiB)
          + optional standalone Flash boot bundles:
            - program.bundle (P10B) @ 0x700000 (XIP 0x8010_0000, <= 512 KiB, 64 KiB aligned)
            - records.bundle (P10R) @ 0x780000 (XIP 0x8018_0000, <= 512 KiB, 64 KiB aligned)
  * v2b : Safe smoke baseline — V2B compressed bitstream @ 0x000000 (<= 6 MiB)
          + eits_smoke_v2.bin @ 0x600000 (<= 64 KiB)

Produces:
  * Per-partition binary images under <out-dir>/partitions/
  * Single merged SPI Flash image <out-dir>/eits_<mode>_spi_flash_merged.bin (0xFF gap fill)
  * Deterministic CRC-32 + SHA-256 manifests: flash_manifest.json, flash_manifest.txt, SHA256SUMS.txt

Includes:
  * --verify <dir> : Byte-for-byte round-trip extraction & manifest verification of a packed directory
  * --self-test    : End-to-end positive (P10 + V2B) and negative (bounds/overlap/align/magic/corrupt) suite
"""

import argparse
import hashlib
import json
import os
import re
import shutil
import struct
import sys
import tempfile
import zlib
from pathlib import Path

sys.dont_write_bytecode = True

# Tang Mega 138K Pro Dock SPI Flash geometry (16 MiB = 128 Mbit MSPI XIP flash)
FLASH_TOTAL_BYTES = 16 * 1024 * 1024       # 0x01000000 (16,777,216 B)
ERASE_BLOCK_BYTES = 64 * 1024              # 0x00010000 (65,536 B)
FLASH_FILL_BYTE = 0xFF

# Default partition map (coordinated with AE350 XIP mapping: Flash 0x600000 -> XIP 0x8000_0000)
BITSTREAM_OFFSET = 0x000000
BITSTREAM_MAX_BYTES = 0x600000             # 6 MiB (ends strictly before 0x600000)

FIRMWARE_OFFSET = 0x600000
FIRMWARE_MAX_BYTES = 0x010000              # 64 KiB (ends strictly before 0x610000; XIP 0x8000_0000)
XIP_BASE_ADDR = 0x80000000

PROGRAM_BUNDLE_OFFSET = 0x700000           # XIP 0x8010_0000 (64 KiB erase-block aligned)
PROGRAM_BUNDLE_MAX_BYTES = 0x080000        # 512 KiB (ends strictly before 0x780000)

RECORDS_BUNDLE_OFFSET = 0x780000           # XIP 0x8018_0000 (64 KiB erase-block aligned)
RECORDS_BUNDLE_MAX_BYTES = 0x080000        # 512 KiB (ends strictly before 0x800000)

# Gowin GW5AST-LV138FPG676AC1/I0 rev B bitstream constants
EXPECTED_PART = "GW5AST-LV138FPG676AC1/I0"
EXPECTED_DEVICE = "GW5AST-138"
EXPECTED_DEV_VER = "B"
GOWIN_ARORA5_SYNC = b"\xff" * 24 + b"\xde\xde\xde\xde"

# P10 bundle header constants (eits_program.h / gen_p10_program.py / gen_p10_records.py)
P10B_MAGIC = 0x42303150                    # 'P10B'
P10B_VERSION = 2
P10R_MAGIC = 0x52303150                    # 'P10R'
P10R_VERSION = 1
BUNDLE_HEADER_BYTES = 512
BUNDLE_NODE_COUNT = 84


class FlashPackError(ValueError):
    """Raised when any Flash layout, alignment, size, magic, or checksum check fails."""


def sha256_bytes(data):
    return hashlib.sha256(data).hexdigest()


def crc32_bytes(data):
    return zlib.crc32(data) & 0xFFFFFFFF


def parse_int_auto(val):
    try:
        return int(str(val), 0)
    except ValueError as exc:
        raise argparse.ArgumentTypeError("Invalid integer: %s" % val) from exc


def align_up(n, align):
    return ((n + align - 1) // align) * align


def parse_and_convert_fs(fs_path):
    """Validate a Gowin .fs bitstream header and deterministically convert bitlines to compressed .bin bytes."""
    text = fs_path.read_text(encoding="ascii", errors="strict")
    meta = {}
    bit_lines = []
    for ln in text.splitlines():
        s = ln.strip()
        if not s:
            continue
        if s.startswith("//"):
            m = re.match(r"^//([^:]+):\s*(.*)$", s)
            if m:
                meta[m.group(1).strip()] = m.group(2).strip()
        else:
            if not set(s) <= {"0", "1"}:
                raise FlashPackError("Invalid non-binary line in .fs file %s" % fs_path)
            bit_lines.append(s)

    if meta.get("Device") != EXPECTED_DEVICE:
        raise FlashPackError(".fs Device mismatch in %s: got %r, expected %r" % (fs_path, meta.get("Device"), EXPECTED_DEVICE))
    if meta.get("Device Version") != EXPECTED_DEV_VER:
        raise FlashPackError(".fs Device Version mismatch in %s: got %r, expected %r" % (fs_path, meta.get("Device Version"), EXPECTED_DEV_VER))
    if meta.get("Part Number") != EXPECTED_PART:
        raise FlashPackError(".fs Part Number mismatch in %s: got %r, expected %r" % (fs_path, meta.get("Part Number"), EXPECTED_PART))
    if meta.get("Compress") != "ON":
        raise FlashPackError(".fs Compress is %r (expected 'ON' so bitstream fits < 6 MiB)" % meta.get("Compress"))
    if meta.get("CRCCheck") != "ON":
        raise FlashPackError(".fs CRCCheck is %r (expected 'ON')" % meta.get("CRCCheck"))
    if meta.get("JTAGAsRegularIO") != "OFF":
        raise FlashPackError(".fs JTAGAsRegularIO is %r (expected 'OFF' to avoid bricking JTAG)" % meta.get("JTAGAsRegularIO"))

    bits = "".join(bit_lines)
    if not bits or (len(bits) % 8) != 0:
        raise FlashPackError(".fs bit payload length %d is empty or not byte-aligned in %s" % (len(bits), fs_path))

    raw = int(bits, 2).to_bytes(len(bits) // 8, "big")
    return raw, meta


def load_bitstream(bitstream_path, fs_path=None):
    """Load and validate compressed bitstream (.bin or .fs), cross-checking .fs if provided."""
    bp = Path(bitstream_path)
    if not bp.is_file():
        raise FlashPackError("Bitstream file not found: %s" % bp)

    fs_meta = None
    fs_resolved = Path(fs_path) if fs_path else None

    if bp.suffix.lower() == ".fs":
        raw, fs_meta = parse_and_convert_fs(bp)
        fs_resolved = bp
    else:
        raw = bp.read_bytes()
        if raw.startswith(b"//Copyright") or raw.startswith(b"//"):
            raise FlashPackError("File %s looks like ASCII .fs text, not a binary .bin bitstream!" % bp)
        if fs_resolved is not None:
            if not fs_resolved.is_file():
                raise FlashPackError("Explicit .fs file not found: %s" % fs_resolved)
            fs_raw, fs_meta = parse_and_convert_fs(fs_resolved)
            if fs_raw != raw:
                raise FlashPackError(
                    "Bitstream mismatch: converted .fs (%d B, sha256=%s) != .bin (%d B, sha256=%s)"
                    % (len(fs_raw), sha256_bytes(fs_raw)[:12], len(raw), sha256_bytes(raw)[:12])
                )

    if len(raw) == 0:
        raise FlashPackError("Bitstream is empty: %s" % bp)
    if len(raw) > BITSTREAM_MAX_BYTES:
        raise FlashPackError(
            "Bitstream size %d B exceeds 6 MiB limit (%d B, must end before 0x%06X)"
            % (len(raw), BITSTREAM_MAX_BYTES, FIRMWARE_OFFSET)
        )
    if not raw.startswith(GOWIN_ARORA5_SYNC):
        raise FlashPackError(
            "Bitstream %s does not start with Gowin Arora V sync preamble (got %s)"
            % (bp, raw[:32].hex())
        )
    return raw, fs_resolved, fs_meta


def load_firmware(fw_path):
    fp = Path(fw_path)
    if not fp.is_file():
        raise FlashPackError("Firmware file not found: %s" % fp)
    raw = fp.read_bytes()
    if len(raw) == 0:
        raise FlashPackError("Firmware image is empty: %s" % fp)
    if raw.startswith(b"\x7fELF"):
        raise FlashPackError("Firmware %s is an ELF file, not a flat raw .bin image!" % fp)
    if len(raw) > FIRMWARE_MAX_BYTES:
        raise FlashPackError(
            "Firmware size %d B exceeds 64 KiB XIP limit (%d B, must end before 0x%06X)"
            % (len(raw), FIRMWARE_MAX_BYTES, FIRMWARE_OFFSET + FIRMWARE_MAX_BYTES)
        )
    if (len(raw) % 4) != 0:
        raise FlashPackError("Firmware size %d B is not 32-bit word aligned" % len(raw))
    return raw


def validate_p10b_bundle(raw, path_label):
    if len(raw) < BUNDLE_HEADER_BYTES:
        raise FlashPackError("Program bundle %s too small (%d B < %d B)" % (path_label, len(raw), BUNDLE_HEADER_BYTES))
    magic, version, hdr_bytes, total_bytes, node_count = struct.unpack_from("<IHHII", raw, 0)
    if magic != P10B_MAGIC:
        raise FlashPackError("Program bundle %s bad magic 0x%08X (expected P10B 0x%08X)" % (path_label, magic, P10B_MAGIC))
    if version != P10B_VERSION:
        raise FlashPackError("Program bundle %s bad version %d (expected %d)" % (path_label, version, P10B_VERSION))
    if hdr_bytes != BUNDLE_HEADER_BYTES or node_count != BUNDLE_NODE_COUNT:
        raise FlashPackError("Program bundle %s unexpected header=%d nodes=%d" % (path_label, hdr_bytes, node_count))
    if total_bytes != len(raw):
        raise FlashPackError("Program bundle %s header total=%d != file size=%d" % (path_label, total_bytes, len(raw)))
    if (len(raw) % 4) != 0:
        raise FlashPackError("Program bundle %s size %d is not 32-bit word aligned" % (path_label, len(raw)))
    # Verify all 5 section SHA-256 digests
    for i in range(5):
        base = 0x54 + i * 40
        sec_off, sec_len = struct.unpack_from("<II", raw, base)
        sec_sha = raw[base + 8:base + 40].hex()
        if sec_off < BUNDLE_HEADER_BYTES or sec_off + sec_len > len(raw):
            raise FlashPackError("Program bundle %s section %d out of range" % (path_label, i))
        got = sha256_bytes(raw[sec_off:sec_off + sec_len])
        if got != sec_sha:
            raise FlashPackError("Program bundle %s section %d SHA-256 mismatch" % (path_label, i))
    return {
        "magic": "P10B",
        "version": version,
        "node_count": node_count,
        "graph_sha256": raw[0x14:0x34].hex(),
        "weights_sha256": raw[0x34:0x54].hex(),
    }


def validate_p10r_bundle(raw, path_label):
    if len(raw) < BUNDLE_HEADER_BYTES:
        raise FlashPackError("Records bundle %s too small (%d B < %d B)" % (path_label, len(raw), BUNDLE_HEADER_BYTES))
    magic, version, hdr_bytes, total_bytes, node_count = struct.unpack_from("<IHHII", raw, 0)
    if magic != P10R_MAGIC:
        raise FlashPackError("Records bundle %s bad magic 0x%08X (expected P10R 0x%08X)" % (path_label, magic, P10R_MAGIC))
    if version != P10R_VERSION:
        raise FlashPackError("Records bundle %s bad version %d (expected %d)" % (path_label, version, P10R_VERSION))
    if hdr_bytes != BUNDLE_HEADER_BYTES or node_count != BUNDLE_NODE_COUNT:
        raise FlashPackError("Records bundle %s unexpected header=%d nodes=%d" % (path_label, hdr_bytes, node_count))
    if total_bytes != len(raw):
        raise FlashPackError("Records bundle %s header total=%d != file size=%d" % (path_label, total_bytes, len(raw)))
    if (len(raw) % 4) != 0:
        raise FlashPackError("Records bundle %s size %d is not 32-bit word aligned" % (path_label, len(raw)))
    stored_hcrc = struct.unpack_from("<I", raw, 0x1F8)[0]
    calc_hcrc = crc32_bytes(raw[0:0x1F8])
    if stored_hcrc != calc_hcrc:
        raise FlashPackError(
            "Records bundle %s header CRC-32 mismatch: stored 0x%08X != calc 0x%08X"
            % (path_label, stored_hcrc, calc_hcrc)
        )
    # Verify all 6 section SHA-256 digests
    for i in range(6):
        base = 0x54 + i * 40
        sec_off, sec_len = struct.unpack_from("<II", raw, base)
        sec_sha = raw[base + 8:base + 40].hex()
        if sec_off < BUNDLE_HEADER_BYTES or sec_off + sec_len > len(raw):
            raise FlashPackError("Records bundle %s section %d out of range" % (path_label, i))
        got = sha256_bytes(raw[sec_off:sec_off + sec_len])
        if got != sec_sha:
            raise FlashPackError("Records bundle %s section %d SHA-256 mismatch" % (path_label, i))
    return {
        "magic": "P10R",
        "version": version,
        "node_count": node_count,
        "header_crc32": "0x%08x" % stored_hcrc,
        "graph_sha256": raw[0x14:0x34].hex(),
        "params_sha256": raw[0x34:0x54].hex(),
    }


def validate_partition_layout(partitions):
    """Strictly enforce bounds, alignment, zero overlap, and 16 MiB capacity."""
    if not partitions:
        raise FlashPackError("No partitions provided")
    ordered = sorted(partitions, key=lambda p: p["offset"])
    for p in ordered:
        off = p["offset"]
        sz = len(p["data"])
        max_sz = p["max_bytes"]
        align = p["align_bytes"]
        name = p["name"]
        if off < 0:
            raise FlashPackError("Partition '%s' has negative offset %d" % (name, off))
        if align and (off % align) != 0:
            raise FlashPackError(
                "Partition '%s' offset 0x%06X is not aligned to %d B (0x%X)"
                % (name, off, align, align)
            )
        if sz <= 0:
            raise FlashPackError("Partition '%s' is empty" % name)
        if sz > max_sz:
            raise FlashPackError(
                "Partition '%s' size %d B exceeds max partition budget %d B (0x%X)"
                % (name, sz, max_sz, max_sz)
            )
        if off + sz > FLASH_TOTAL_BYTES:
            raise FlashPackError(
                "Partition '%s' end 0x%08X exceeds 16 MiB SPI Flash capacity (0x%08X)"
                % (name, off + sz, FLASH_TOTAL_BYTES)
            )
        if off + max_sz > FLASH_TOTAL_BYTES:
            raise FlashPackError(
                "Partition '%s' reserved region end 0x%08X exceeds 16 MiB SPI Flash capacity"
                % (name, off + max_sz)
            )
    # Pairwise zero-overlap check on both actual data ranges and reserved partition slots
    for a, b in zip(ordered, ordered[1:]):
        a_end = a["offset"] + len(a["data"])
        a_slot_end = a["offset"] + a["max_bytes"]
        if a_end > b["offset"]:
            raise FlashPackError(
                "Partition overlap: '%s' [0x%06X..0x%06X) overlaps '%s' [0x%06X..0x%06X)"
                % (a["name"], a["offset"], a_end, b["name"], b["offset"], b["offset"] + len(b["data"]))
            )
        if a_slot_end > b["offset"]:
            raise FlashPackError(
                "Partition slot overlap: '%s' slot [0x%06X..0x%06X) overlaps '%s' at 0x%06X"
                % (a["name"], a["offset"], a_slot_end, b["name"], b["offset"])
            )
    return ordered


def pack_flash(
    mode,
    bitstream_path,
    firmware_path,
    out_dir,
    fs_path=None,
    program_bundle_path=None,
    records_bundle_path=None,
    program_offset=PROGRAM_BUNDLE_OFFSET,
    records_offset=RECORDS_BUNDLE_OFFSET,
    program_max_bytes=PROGRAM_BUNDLE_MAX_BYTES,
    records_max_bytes=RECORDS_BUNDLE_MAX_BYTES,
    full_16m=False,
):
    if mode not in ("p10", "v2b"):
        raise FlashPackError("Invalid mode %r (expected 'p10' or 'v2b')" % mode)
    if mode == "v2b" and (program_bundle_path or records_bundle_path):
        raise FlashPackError("V2B smoke mode does not accept P10 program/records bundles")
    if bool(program_bundle_path) != bool(records_bundle_path):
        raise FlashPackError("Must provide BOTH --program-bundle and --records-bundle (or neither for UART-only boot)")

    bs_data, fs_resolved, fs_meta = load_bitstream(bitstream_path, fs_path)
    fw_data = load_firmware(firmware_path)

    partitions = [
        {
            "index": 0,
            "name": "bitstream",
            "filename": "00_bitstream_0x%06x.bin" % BITSTREAM_OFFSET,
            "offset": BITSTREAM_OFFSET,
            "max_bytes": BITSTREAM_MAX_BYTES,
            "align_bytes": ERASE_BLOCK_BYTES,
            "xip_addr": None,
            "source_path": str(Path(bitstream_path).resolve()),
            "data": bs_data,
            "metadata": {"fs_path": str(fs_resolved.resolve()) if fs_resolved else None, "fs_meta": fs_meta},
        },
        {
            "index": 1,
            "name": "firmware",
            "filename": "01_firmware_0x%06x.bin" % FIRMWARE_OFFSET,
            "offset": FIRMWARE_OFFSET,
            "max_bytes": FIRMWARE_MAX_BYTES,
            "align_bytes": ERASE_BLOCK_BYTES,
            "xip_addr": XIP_BASE_ADDR,
            "source_path": str(Path(firmware_path).resolve()),
            "data": fw_data,
            "metadata": {},
        },
    ]

    boot_source = "v2b_smoke_xip" if mode == "v2b" else "uart2_tethered"
    if program_bundle_path and records_bundle_path:
        pb_p = Path(program_bundle_path)
        rb_p = Path(records_bundle_path)
        if not pb_p.is_file():
            raise FlashPackError("Program bundle not found: %s" % pb_p)
        if not rb_p.is_file():
            raise FlashPackError("Records bundle not found: %s" % rb_p)
        pb_data = pb_p.read_bytes()
        rb_data = rb_p.read_bytes()
        pb_meta = validate_p10b_bundle(pb_data, str(pb_p))
        rb_meta = validate_p10r_bundle(rb_data, str(rb_p))
        if pb_meta["graph_sha256"] != rb_meta["graph_sha256"]:
            raise FlashPackError(
                "Bundle mismatch: program.bundle graph_sha (%s) != records.bundle graph_sha (%s)"
                % (pb_meta["graph_sha256"][:16], rb_meta["graph_sha256"][:16])
            )
        boot_source = "spi_flash_standalone_with_uart2_fallback"
        pb_xip = XIP_BASE_ADDR + (program_offset - FIRMWARE_OFFSET) if program_offset >= FIRMWARE_OFFSET else None
        rb_xip = XIP_BASE_ADDR + (records_offset - FIRMWARE_OFFSET) if records_offset >= FIRMWARE_OFFSET else None
        partitions.append(
            {
                "index": 2,
                "name": "program_bundle",
                "filename": "02_program_bundle_0x%06x.bin" % program_offset,
                "offset": program_offset,
                "max_bytes": program_max_bytes,
                "align_bytes": ERASE_BLOCK_BYTES,
                "xip_addr": pb_xip,
                "source_path": str(pb_p.resolve()),
                "data": pb_data,
                "metadata": pb_meta,
            }
        )
        partitions.append(
            {
                "index": 3,
                "name": "records_bundle",
                "filename": "03_records_bundle_0x%06x.bin" % records_offset,
                "offset": records_offset,
                "max_bytes": records_max_bytes,
                "align_bytes": ERASE_BLOCK_BYTES,
                "xip_addr": rb_xip,
                "source_path": str(rb_p.resolve()),
                "data": rb_data,
                "metadata": rb_meta,
            }
        )

    ordered = validate_partition_layout(partitions)

    out_path = Path(out_dir)
    part_dir = out_path / "partitions"
    part_dir.mkdir(parents=True, exist_ok=True)

    highest_end = max(p["offset"] + len(p["data"]) for p in ordered)
    merged_size = FLASH_TOTAL_BYTES if full_16m else align_up(highest_end, ERASE_BLOCK_BYTES)
    if merged_size > FLASH_TOTAL_BYTES:
        raise FlashPackError("Merged image size %d exceeds 16 MiB flash capacity" % merged_size)

    merged = bytearray([FLASH_FILL_BYTE]) * merged_size
    manifest_parts = []
    sha_lines = []

    for p in ordered:
        data = p["data"]
        off = p["offset"]
        merged[off:off + len(data)] = data
        rel_part = "partitions/" + p["filename"]
        (out_path / rel_part).write_bytes(data)
        p_sha = sha256_bytes(data)
        p_crc = crc32_bytes(data)
        sha_lines.append("%s  %s\n" % (p_sha, rel_part))
        manifest_parts.append(
            {
                "name": p["name"],
                "file": rel_part,
                "source_path": p["source_path"],
                "offset": off,
                "offset_hex": "0x%06X" % off,
                "size_bytes": len(data),
                "max_bytes": p["max_bytes"],
                "end_offset": off + len(data),
                "end_offset_hex": "0x%06X" % (off + len(data)),
                "erase_block_aligned": (off % ERASE_BLOCK_BYTES) == 0,
                "erase_blocks_spanned": align_up(len(data), ERASE_BLOCK_BYTES) // ERASE_BLOCK_BYTES,
                "xip_addr_hex": ("0x%08X" % p["xip_addr"]) if p["xip_addr"] is not None else None,
                "crc32": "0x%08x" % p_crc,
                "sha256": p_sha,
                "metadata": p["metadata"],
            }
        )

    merged_name = "eits_%s_spi_flash_merged.bin" % mode
    merged_bytes = bytes(merged)
    (out_path / merged_name).write_bytes(merged_bytes)
    merged_sha = sha256_bytes(merged_bytes)
    merged_crc = crc32_bytes(merged_bytes)
    sha_lines.append("%s  %s\n" % (merged_sha, merged_name))

    fs_record = None
    if fs_resolved is not None and fs_resolved.is_file():
        fs_bytes = fs_resolved.read_bytes()
        fs_record = {
            "source_path": str(fs_resolved.resolve()),
            "size_bytes": len(fs_bytes),
            "sha256": sha256_bytes(fs_bytes),
            "crc32": "0x%08x" % crc32_bytes(fs_bytes),
            "meta": fs_meta,
        }

    total_payload_bytes = sum(len(p["data"]) for p in ordered)
    manifest = {
        "schema_version": 1,
        "board": "Sipeed Tang Mega 138K Pro Dock",
        "fpga_part": EXPECTED_PART,
        "device_version": EXPECTED_DEV_VER,
        "mode": mode,
        "boot_source": boot_source,
        "flash_capacity_bytes": FLASH_TOTAL_BYTES,
        "erase_block_bytes": ERASE_BLOCK_BYTES,
        "fill_byte": "0x%02X" % FLASH_FILL_BYTE,
        "total_payload_bytes": total_payload_bytes,
        "free_bytes_in_16m": FLASH_TOTAL_BYTES - highest_end,
        "merged_image": {
            "file": merged_name,
            "size_bytes": merged_size,
            "full_16m_padded": full_16m,
            "crc32": "0x%08x" % merged_crc,
            "sha256": merged_sha,
        },
        "bitstream_fs": fs_record,
        "partitions": manifest_parts,
    }

    manifest_json_text = json.dumps(manifest, indent=2, sort_keys=False) + "\n"
    (out_path / "flash_manifest.json").write_text(manifest_json_text, encoding="utf-8")

    # Human-readable manifest TXT
    lines = [
        "EyeInTheSky Tang Mega 138K Pro Dock — SPI Flash Manifest",
        "========================================================================================",
        "Mode            : %s (%s)" % (mode, boot_source),
        "FPGA Part       : %s (Device Version %s)" % (EXPECTED_PART, EXPECTED_DEV_VER),
        "SPI Flash Size  : %d B (16 MiB), Erase Block: %d B (64 KiB), Fill: 0x%02X"
        % (FLASH_TOTAL_BYTES, ERASE_BLOCK_BYTES, FLASH_FILL_BYTE),
        "Payload Total   : %d B (%.2f MiB), Highest End: 0x%06X, Free: %d B (%.2f MiB)"
        % (total_payload_bytes, total_payload_bytes / 1048576.0, highest_end, FLASH_TOTAL_BYTES - highest_end, (FLASH_TOTAL_BYTES - highest_end) / 1048576.0),
        "Merged Image    : %s (%d B, CRC32=%s, SHA256=%s)" % (merged_name, merged_size, manifest["merged_image"]["crc32"], merged_sha),
        "",
        "%-16s %-10s %-10s %-10s %-12s %-10s %-16s"
        % ("Partition", "Offset", "End", "Size (B)", "Budget (B)", "XIP Addr", "CRC-32"),
        "-" * 88,
    ]
    for mp in manifest_parts:
        lines.append(
            "%-16s %-10s %-10s %-10d %-12d %-10s %-16s"
            % (
                mp["name"],
                mp["offset_hex"],
                mp["end_offset_hex"],
                mp["size_bytes"],
                mp["max_bytes"],
                mp["xip_addr_hex"] or "-",
                mp["crc32"],
            )
        )
        lines.append("  file   : %s" % mp["file"])
        lines.append("  sha256 : %s" % mp["sha256"])
    if fs_record:
        lines.append("")
        lines.append("Verified .fs    : %s (%d B, SHA256=%s)" % (fs_record["source_path"], fs_record["size_bytes"], fs_record["sha256"]))
    lines.append("========================================================================================")
    (out_path / "flash_manifest.txt").write_text("\n".join(lines) + "\n", encoding="utf-8")

    sha_lines.append("%s  flash_manifest.json\n" % sha256_bytes(manifest_json_text.encode("utf-8")))
    (out_path / "SHA256SUMS.txt").write_text("".join(sha_lines), encoding="utf-8")

    return manifest


def verify_packed_dir(pack_dir):
    """Verify manifest, per-partition checksums, merged image checksums, byte-for-byte extraction, and 0xFF gaps."""
    root = Path(pack_dir)
    mf_path = root / "flash_manifest.json"
    if not mf_path.is_file():
        raise FlashPackError("Missing flash_manifest.json in %s" % root)
    mf = json.loads(mf_path.read_text(encoding="utf-8"))

    merged_info = mf["merged_image"]
    merged_path = root / merged_info["file"]
    if not merged_path.is_file():
        raise FlashPackError("Missing merged image: %s" % merged_path)
    merged = merged_path.read_bytes()
    if len(merged) != merged_info["size_bytes"]:
        raise FlashPackError("Merged size mismatch: disk %d != manifest %d" % (len(merged), merged_info["size_bytes"]))
    if sha256_bytes(merged) != merged_info["sha256"]:
        raise FlashPackError("Merged image SHA-256 mismatch!")
    if ("0x%08x" % crc32_bytes(merged)) != merged_info["crc32"]:
        raise FlashPackError("Merged image CRC-32 mismatch!")

    # Track occupied ranges to verify all gaps are strictly 0xFF
    occupied = []
    for mp in mf["partitions"]:
        pp = root / mp["file"]
        if not pp.is_file():
            raise FlashPackError("Missing partition file: %s" % pp)
        pdata = pp.read_bytes()
        off = mp["offset"]
        sz = mp["size_bytes"]
        if len(pdata) != sz:
            raise FlashPackError("Partition '%s' size mismatch: disk %d != manifest %d" % (mp["name"], len(pdata), sz))
        if sha256_bytes(pdata) != mp["sha256"]:
            raise FlashPackError("Partition '%s' SHA-256 mismatch!" % mp["name"])
        if ("0x%08x" % crc32_bytes(pdata)) != mp["crc32"]:
            raise FlashPackError("Partition '%s' CRC-32 mismatch!" % mp["name"])
        if off + sz > len(merged):
            raise FlashPackError("Partition '%s' exceeds merged image bounds" % mp["name"])
        extracted = merged[off:off + sz]
        if extracted != pdata:
            raise FlashPackError("Round-trip extraction mismatch for partition '%s' at 0x%06X!" % (mp["name"], off))
        occupied.append((off, off + sz, mp["name"]))

    # Verify zero overlap & 0xFF gaps
    occupied.sort()
    cursor = 0
    for start, end, name in occupied:
        if start < cursor:
            raise FlashPackError("Manifest partition overlap at '%s' (start 0x%06X < prev end 0x%06X)" % (name, start, cursor))
        gap = merged[cursor:start]
        if gap and any(b != FLASH_FILL_BYTE for b in gap):
            raise FlashPackError("Non-0xFF byte found in gap [0x%06X..0x%06X) before '%s'" % (cursor, start, name))
        cursor = end
    tail = merged[cursor:]
    if tail and any(b != FLASH_FILL_BYTE for b in tail):
        raise FlashPackError("Non-0xFF byte found in trailing pad [0x%06X..0x%06X)" % (cursor, len(merged)))

    # Verify SHA256SUMS.txt
    sums_path = root / "SHA256SUMS.txt"
    if not sums_path.is_file():
        raise FlashPackError("Missing SHA256SUMS.txt in %s" % root)
    for ln in sums_path.read_text(encoding="utf-8").splitlines():
        ln = ln.strip()
        if not ln:
            continue
        expected_sha, rel_file = ln.split(None, 1)
        target = root / rel_file.strip()
        if not target.is_file():
            raise FlashPackError("SHA256SUMS entry missing file: %s" % rel_file)
        if sha256_bytes(target.read_bytes()) != expected_sha:
            raise FlashPackError("SHA256SUMS mismatch for %s" % rel_file)

    return mf


def run_self_test(args):
    script_dir = Path(__file__).resolve().parent
    fpga_dir = script_dir.parent.parent
    repo_root = fpga_dir.parent

    scratch = Path(args.self_test_dir) if args.self_test_dir else (
        repo_root / "Documents/Report/Progress/evidence_20261201_000217_d1_closure.9mXAcc/bringup_kit/pack_selftest"
    )
    if scratch.exists():
        shutil.rmtree(scratch)
    scratch.mkdir(parents=True, exist_ok=True)

    # Locate real files
    p10_bin = Path(args.bitstream) if args.bitstream else (fpga_dir / "impl_p10/20261125_ppa_w4e_exp3/eits_soc_top_p10.bin")
    p10_fs = Path(args.fs) if args.fs else (fpga_dir / "impl_p10/20261125_ppa_w4e_exp3/eits_soc_top_p10.fs")

    # Prefer fresh firmware/bin/eits_ae350_p10.bin (if built by fw-engineer), else Dec 1 evidence binary
    if args.firmware:
        p10_fw = Path(args.firmware)
    else:
        live_fw = fpga_dir / "firmware/bin/eits_ae350_p10.bin"
        ev_fw = repo_root / "Documents/Report/Progress/evidence_20261201_000217_d1_closure.9mXAcc/fw/eits_ae350_p10.bin"
        if live_fw.is_file() and live_fw.stat().st_size > 38000:
            p10_fw = live_fw
        elif ev_fw.is_file():
            p10_fw = ev_fw
        else:
            p10_fw = live_fw

    pb_path = Path(args.program_bundle) if args.program_bundle else (fpga_dir / "firmware/bundles/program.bundle")
    rb_path = Path(args.records_bundle) if args.records_bundle else (fpga_dir / "firmware/bundles/records.bundle")

    v2b_bin = fpga_dir / "src/board/eits_soc.bin"
    v2b_fs = fpga_dir / "src/board/eits_soc.fs"
    v2b_fw = fpga_dir / "src/board/eits_smoke_v2.bin"

    print("================================================================================")
    print("pack_p10_flash.py --self-test")
    print("================================================================================")
    print("Scratch dir    : %s" % scratch)
    print("P10 bitstream  : %s" % p10_bin)
    print("P10 .fs        : %s" % p10_fs)
    print("P10 firmware   : %s" % p10_fw)
    print("P10 bundles    : %s, %s (present=%s)" % (pb_path, rb_path, pb_path.is_file() and rb_path.is_file()))
    print("V2B artifacts  : %s + %s" % (v2b_bin, v2b_fw))

    # 1. Positive test: V2B smoke mode (with .fs cross-check)
    v2b_out = scratch / "v2b_pack"
    mf_v2b = pack_flash("v2b", v2b_bin, v2b_fw, v2b_out, fs_path=v2b_fs)
    verify_packed_dir(v2b_out)
    print("[PASS] Test 1 (V2B smoke pack + .fs cross-check + round-trip verify): %d partitions, merged=%d B"
          % (len(mf_v2b["partitions"]), mf_v2b["merged_image"]["size_bytes"]))

    # 2. Positive test: P10 mode (standalone Flash bundles if present, plus UART-only test)
    p10_uart_out = scratch / "p10_uart_pack"
    mf_p10_uart = pack_flash("p10", p10_bin, p10_fw, p10_uart_out, fs_path=p10_fs)
    verify_packed_dir(p10_uart_out)
    print("[PASS] Test 2 (P10 UART-only pack + .fs cross-check + round-trip verify): %d partitions, merged=%d B"
          % (len(mf_p10_uart["partitions"]), mf_p10_uart["merged_image"]["size_bytes"]))

    # 3. Positive test: P10 from .fs conversion directly matches .bin SHA-256
    p10_fs_out = scratch / "p10_from_fs_pack"
    mf_p10_fs = pack_flash("p10", p10_fs, p10_fw, p10_fs_out)
    verify_packed_dir(p10_fs_out)
    if mf_p10_fs["partitions"][0]["sha256"] != mf_p10_uart["partitions"][0]["sha256"]:
        raise FlashPackError("Self-test FAIL: .fs->.bin conversion SHA differed from .bin!")
    print("[PASS] Test 3 (P10 .fs->.bin deterministic conversion exact byte match): sha256=%s"
          % mf_p10_fs["partitions"][0]["sha256"][:16])

    # 4. Positive test: P10 standalone Flash boot with real program.bundle + records.bundle
    if pb_path.is_file() and rb_path.is_file():
        p10_full_out = scratch / "p10_full_pack"
        mf_p10_full = pack_flash(
            "p10",
            p10_bin,
            p10_fw,
            p10_full_out,
            fs_path=p10_fs,
            program_bundle_path=pb_path,
            records_bundle_path=rb_path,
            program_offset=args.program_offset,
            records_offset=args.records_offset,
        )
        verify_packed_dir(p10_full_out)
        # Verify determinism: second pack produces identical merged SHA-256
        p10_repro_out = scratch / "p10_full_repro"
        mf_repro = pack_flash(
            "p10",
            p10_bin,
            p10_fw,
            p10_repro_out,
            fs_path=p10_fs,
            program_bundle_path=pb_path,
            records_bundle_path=rb_path,
            program_offset=args.program_offset,
            records_offset=args.records_offset,
        )
        if mf_repro["merged_image"]["sha256"] != mf_p10_full["merged_image"]["sha256"]:
            raise FlashPackError("Self-test FAIL: non-deterministic merged image!")
        shutil.rmtree(p10_repro_out)
        print("[PASS] Test 4 (P10 full 4-partition standalone pack + determinism + round-trip verify): merged=%d B sha256=%s"
              % (mf_p10_full["merged_image"]["size_bytes"], mf_p10_full["merged_image"]["sha256"][:16]))
    else:
        print("[SKIP] Test 4 (P10 4-partition standalone pack): bundles not yet present at %s" % pb_path.parent)

    # 5. Negative tests (proving guardrails actually reject bad inputs)
    neg_dir = scratch / "neg_tmp"
    neg_dir.mkdir(parents=True, exist_ok=True)

    def expect_fail(label, fn):
        try:
            fn()
        except FlashPackError as exc:
            print("[PASS] Neg-%s rejected as expected: %s" % (label, exc))
            return
        raise FlashPackError("Self-test FAIL: Neg-%s unexpectedly SUCCEEDED!" % label)

    # 5a: Oversized bitstream (> 6 MiB)
    big_bs = neg_dir / "oversize_bs.bin"
    big_bs.write_bytes(GOWIN_ARORA5_SYNC + b"\x00" * (BITSTREAM_MAX_BYTES + 4 - len(GOWIN_ARORA5_SYNC)))
    expect_fail("oversize-bitstream", lambda: pack_flash("v2b", big_bs, v2b_fw, neg_dir / "o1"))

    # 5b: Oversized firmware (> 64 KiB)
    big_fw = neg_dir / "oversize_fw.bin"
    big_fw.write_bytes(b"\x13\x00\x00\x00" * ((FIRMWARE_MAX_BYTES // 4) + 1))
    expect_fail("oversize-firmware", lambda: pack_flash("v2b", v2b_bin, big_fw, neg_dir / "o2"))

    # 5c: Unaligned bundle offset (not 64 KiB aligned)
    if pb_path.is_file() and rb_path.is_file():
        expect_fail(
            "unaligned-bundle",
            lambda: pack_flash(
                "p10", p10_bin, p10_fw, neg_dir / "o3",
                program_bundle_path=pb_path, records_bundle_path=rb_path,
                program_offset=0x701000, records_offset=0x780000,
            ),
        )
        # 5d: Overlapping bundle offsets
        expect_fail(
            "overlapping-bundles",
            lambda: pack_flash(
                "p10", p10_bin, p10_fw, neg_dir / "o4",
                program_bundle_path=pb_path, records_bundle_path=rb_path,
                program_offset=0x700000, records_offset=0x740000,
            ),
        )

    # 5e: Bad P10B magic
    bad_pb = neg_dir / "bad_p10b.bundle"
    bad_pb.write_bytes(b"NOPE" + b"\x00" * 512)
    expect_fail("bad-p10b-magic", lambda: validate_p10b_bundle(bad_pb.read_bytes(), str(bad_pb)))

    # 5f: Corrupted byte in merged image caught by verify_packed_dir
    corrupt_dir = neg_dir / "corrupt_v2b"
    shutil.copytree(v2b_out, corrupt_dir)
    mp_file = corrupt_dir / mf_v2b["merged_image"]["file"]
    buf = bytearray(mp_file.read_bytes())
    buf[FIRMWARE_OFFSET + 8] ^= 0x01
    mp_file.write_bytes(bytes(buf))
    expect_fail("corrupt-merged-verify", lambda: verify_packed_dir(corrupt_dir))

    shutil.rmtree(neg_dir)
    print("================================================================================")
    print("PACK_P10_FLASH SELF-TEST: PASS")
    print("================================================================================")
    return 0


def build_parser():
    p = argparse.ArgumentParser(
        description="Deterministic 16 MiB SPI Flash packer & validator for EyeInTheSky Tang Mega 138K Pro Dock."
    )
    p.add_argument("--mode", choices=("p10", "v2b"), default="p10", help="Target image mode (default: p10)")
    p.add_argument("--bitstream", help="Path to compressed bitstream (.bin or .fs)")
    p.add_argument("--fs", help="Optional .fs path to validate metadata & cross-check byte equality with .bin")
    p.add_argument("--firmware", help="Path to AE350 firmware raw .bin (eits_ae350_p10.bin or eits_smoke_v2.bin)")
    p.add_argument("--program-bundle", help="Path to P10B program.bundle (standalone Flash boot)")
    p.add_argument("--records-bundle", help="Path to P10R records.bundle (standalone Flash boot)")
    p.add_argument("--program-offset", type=parse_int_auto, default=PROGRAM_BUNDLE_OFFSET,
                   help="Flash offset for program.bundle (default: 0x%06X)" % PROGRAM_BUNDLE_OFFSET)
    p.add_argument("--records-offset", type=parse_int_auto, default=RECORDS_BUNDLE_OFFSET,
                   help="Flash offset for records.bundle (default: 0x%06X)" % RECORDS_BUNDLE_OFFSET)
    p.add_argument("--full-16m", action="store_true", help="Pad merged image with 0xFF to full 16 MiB (default: trim to 64 KiB block after last partition)")
    p.add_argument("--out-dir", help="Output directory for partitions/, merged image, and manifests")
    p.add_argument("--verify", metavar="DIR", help="Verify an already-packed directory (checksums + byte-for-byte round-trip extraction)")
    p.add_argument("--self-test", action="store_true", help="Run built-in positive and negative self-test suite")
    p.add_argument("--self-test-dir", help="Override scratch output directory for --self-test")
    return p


def main(argv=None):
    parser = build_parser()
    args = parser.parse_args(argv)
    try:
        if args.self_test:
            return run_self_test(args)
        if args.verify:
            mf = verify_packed_dir(args.verify)
            print("VERIFY PASS: %s (%s, %d partitions, merged=%d B, sha256=%s)"
                  % (args.verify, mf["mode"], len(mf["partitions"]), mf["merged_image"]["size_bytes"], mf["merged_image"]["sha256"]))
            return 0
        if not args.bitstream or not args.firmware or not args.out_dir:
            parser.error("Packing requires --bitstream, --firmware, and --out-dir (or use --verify / --self-test)")
        mf = pack_flash(
            mode=args.mode,
            bitstream_path=args.bitstream,
            firmware_path=args.firmware,
            out_dir=args.out_dir,
            fs_path=args.fs,
            program_bundle_path=args.program_bundle,
            records_bundle_path=args.records_bundle,
            program_offset=args.program_offset,
            records_offset=args.records_offset,
            full_16m=args.full_16m,
        )
        verify_packed_dir(args.out_dir)
        print((Path(args.out_dir) / "flash_manifest.txt").read_text(encoding="utf-8"), end="")
        print("PACK_P10_FLASH: PASS (round-trip verified -> %s)" % args.out_dir)
        return 0
    except FlashPackError as exc:
        print("PACK_P10_FLASH: ERROR: %s" % exc, file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
