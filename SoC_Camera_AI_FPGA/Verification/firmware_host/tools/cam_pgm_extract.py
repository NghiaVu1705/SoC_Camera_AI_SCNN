#!/usr/bin/env python3
"""cam_pgm_extract.py - pull the camera image out of a raw serial capture.

The firmware built with EITS_V1_CAMERA=1 EITS_CAM_DUMP=1 sends, after the ASCII preview,

    @@EITS-CAM-PGM-BEGIN@@ w=160 h=90 bytes=14400\\r\\n
    P5\\n160 90\\n255\\n  + 14400 raw gray bytes
    \\r\\n@@EITS-CAM-PGM-END@@\\r\\n

Capture the port as raw bytes (no terminal program that rewrites line ends), e.g. on macOS

    stty -f /dev/tty.usbserial-XXXX 115200 raw -echo
    cat /dev/tty.usbserial-XXXX > cap.bin &        # then power-cycle the board, or type r on the port:
    printf r > /dev/tty.usbserial-XXXX             # re-runs the whole test, the image is sent again
    python3 -B tools/cam_pgm_extract.py cap.bin cam.pgm      # last image of the capture; open cam.pgm in Preview

Exit status 0 = a complete, correctly framed image was written.
"""
import sys
sys.dont_write_bytecode = True

import argparse
import re

BEGIN = re.compile(rb"@@EITS-CAM-PGM-BEGIN@@ w=(\d+) h=(\d+) bytes=(\d+)\r?\n")
END = b"@@EITS-CAM-PGM-END@@"


def extract_all(data):
    """-> list of complete PGM byte strings found in `data` (header + pixels)."""
    out = []
    for m in BEGIN.finditer(data):
        w, h, n = (int(g) for g in m.groups())
        if w * h != n:
            raise ValueError("marker says %dx%d but %d bytes" % (w, h, n))
        hdr = b"P5\n%d %d\n255\n" % (w, h)
        j = m.end()
        if data[j:j + len(hdr)] != hdr:
            raise ValueError("PGM header after the marker is %r, expected %r" % (data[j:j + len(hdr)], hdr))
        body = data[j + len(hdr):j + len(hdr) + n]
        if len(body) != n:
            raise ValueError("capture ends inside the image (%d of %d bytes)" % (len(body), n))
        if END not in data[j + len(hdr) + n:j + len(hdr) + n + 40]:
            raise ValueError("end marker not found right after the pixels (bytes lost or inserted on the way?)")
        out.append(hdr + body)
    return out


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("capture", help="raw serial capture")
    ap.add_argument("out", help="output .pgm (with --all: a number is inserted before the extension)")
    ap.add_argument("--all", action="store_true", help="write every image of the capture, not just the last one")
    args = ap.parse_args()

    with open(args.capture, "rb") as f:
        images = extract_all(f.read())
    if not images:
        print("cam_pgm_extract: no image found (is the firmware built with EITS_CAM_DUMP=1?)", file=sys.stderr)
        return 1
    if args.all:
        stem, dot, ext = args.out.rpartition(".")
        for i, img in enumerate(images):
            name = "%s_%d%s%s" % (stem if dot else args.out, i + 1, dot, ext if dot else "")
            with open(name, "wb") as f:
                f.write(img)
            print("cam_pgm_extract: wrote %s (%d bytes)" % (name, len(img)))
    else:
        with open(args.out, "wb") as f:
            f.write(images[-1])
        print("cam_pgm_extract: wrote %s (%d bytes, image %d of %d)" % (args.out, len(images[-1]), len(images), len(images)))
    return 0


if __name__ == "__main__":
    sys.exit(main())
