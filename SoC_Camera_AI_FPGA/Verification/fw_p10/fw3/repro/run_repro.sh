#!/bin/sh
# run_repro.sh <OUTDIR> - builds and runs the reproductions of the findings of the FW3 verification (nothing is written into the package)
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
OUT=${1:?usage: run_repro.sh <OUTDIR>}
FPGA=$(cd "$HERE/../../../.." && pwd)
FWT=$FPGA/firmware/target/ae350_smoke
SRC=${FW3_SRC:-$FWT/src}
mkdir -p "$OUT"
CF="-std=c11 -O1 -g -DHOST_TEST -I$SRC -I$FWT/bsp -I$HERE/.."
echo "== repro_cover_in_ddr (expected hardened result: expect rc=-1; exit 139 = crash)"
cc $CF -fno-builtin -D_FORTIFY_SOURCE=0 "$HERE/repro_cover_in_ddr.c" "$HERE/../fw3_memshim.c" "$SRC/eits_head.c" "$SRC/eits_p10_headasm.c" "$SRC/eits_p10_mem.c" "$SRC/eits_crc.c" -o "$OUT/repro_cover" 2>/dev/null
"$OUT/repro_cover"; echo "exit status $?"
echo "== repro_mock_record"
cc $CF "$HERE/repro_mock_record.c" "$SRC/eits_head.c" "$SRC/eits_crc.c" -o "$OUT/repro_mock" && "$OUT/repro_mock"
