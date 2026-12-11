#!/bin/zsh
# Chạy toàn bộ testbench đơn vị của các khối mới của ảnh V2 (video, DDR3 sequencer, VID CSR) bằng iverilog. Mọi đầu ra nằm ở thư mục
# tạm NGOÀI repo (đối số 1, phải dưới /private/tmp hoặc /tmp; mặc định /private/tmp/eits_cc/vid_unit_<stamp>).
# Cách dùng: sim/run_vid_unit.sh [OUTDIR] [bench ...]      (mặc định: tất cả; tên bench ở bảng dưới, không có tiền tố tb_)
#   lock_qual      eits_lock_qual                        (chuẩn lọc LOCK 2 ms của PLL TMDS)
#   vid_cam_tap    eits_vid_cam_tap                      (bộ lấy pixel PCLK cho cầu camera -> VFB)
#   vid_snap       eits_vid_snap + eits_vid_sync1 + eits_vid_tog_x   (bắt chéo miền clock)
#   vid_pat        eits_vid_pat                          (PRBS16 theo khung và thanh màu)
#   vid_crc        eits_vid_crc                          (CRC-32 theo khung, so với zlib.crc32)
#   vid_ddr_mon    eits_vid_ddr_mon                      (bộ giám sát native UI thụ động)
#   ddr_shell_min  eits_ddr_seq_min + eits_ddr3_exact_shell (biến thể MIN của bộ tuần tự DDR3)
#   dvi_release    eits_dvi_tx_wrapper (rtl/vid, bản nosclk)   (nhả reset DVI chỉ ở blanking, không có ống serial)
#   dvi_release_pred  eits_dvi_tx_wrapper (rtl_variants/eits_dvi_tx_wrapper_pred.v, nguyên văn tiền nhiệm)   (cùng testbench, có điều kiện serial_clk)
#   vid_csr        eits_vid_csr qua eits_exts_ahb_slave (HAS_VID = 1)
# In "PASS <bench>" hoặc "FAIL <bench>" cho từng bench, rồi "run_vid_unit: N/M PASS"; mã thoát 0 khi tất cả PASS, 1 nếu có FAIL, 2 nếu lỗi biên dịch.
# Biến môi trường:
#   MUTDIR   thư mục chứa các bản RTL đã bị đột biến: tệp nào trùng basename với tệp RTL trong danh sách thì được dùng thay (chỉ cho thử đột biến)
#   VID_UNIT_TIMEOUT   giây tối đa cho một lần vvp (mặc định 900); quá hạn tính là FAIL
#   VID_UNIT_PLUSARGS  đối số thêm cho vvp: +QUICK bỏ phần dài của vid_pat (một khung 1650 x 750 thật), rút ngắn vid_ddr_mon (bỏ kịch bản L bão hoà ~70.000 chu kỳ) và rút gọn các vòng quét của vid_csr (ngưỡng bao phủ thấp hơn);
#                      +LONG chạy thêm timeout lock 2,5 triệu nhịp và timeout hiệu chỉnh 12,5 triệu nhịp với hằng số THẬT của ddr_shell_min (khoảng 15 đến 30 phút; đặt VID_UNIT_TIMEOUT >= 3600, mặc định 900 s không đủ);
#                      +NOREAL bỏ instance hằng số thật của ddr_shell_min; +VERBOSE in từng pha của vid_csr
# Thời gian tham khảo (máy không tải): lock_qual 12 s, vid_cam_tap 3 s, vid_snap 11 s, vid_pat 24 s (2 s với +QUICK), vid_crc 8 s, vid_ddr_mon 45 s (11 s với +QUICK),
#   ddr_shell_min 8 s, dvi_release 3 s, vid_csr 35 s; tất cả khoảng 2,5 phút.
# Vector vàng (CRC-32 của zlib, chuỗi PRBS16) do python3 -B sinh ra trong OUTDIR/vec trước khi chạy.
set -u
HERE=${0:A:h}
SOC=${HERE:h}                      # hardware/fpga/soc
RTL=$SOC/rtl
VID=$RTL/vid
CAM=$RTL/cam
MOD=$HERE/models
OUT=${1:-/private/tmp/eits_cc/vid_unit_$(date -u +%Y%m%dT%H%M%SZ)}
shift 2>/dev/null
case $OUT in
  /private/tmp/*|/tmp/*) ;;
  *) echo "run_vid_unit: OUTDIR must be under /private/tmp (got $OUT)"; exit 2 ;;
esac
ALL=(lock_qual vid_cam_tap vid_snap vid_pat vid_crc vid_ddr_mon ddr_shell_min dvi_release dvi_release_pred vid_csr)
BENCHES=($@)
(( ${#BENCHES} )) || BENCHES=($ALL)
mkdir -p "$OUT/vec"
TMO=${VID_UNIT_TIMEOUT:-900}

# ---- vector vàng (python3 -B, thư viện chuẩn)
python3 -B - "$OUT/vec" <<'PY' || exit 2
import sys, zlib, random
out = sys.argv[1]
rnd = random.Random(20261107)

def words_to_bytes(ws):
    b = bytearray()
    for w in ws:
        b.append(w & 0xFF); b.append((w >> 8) & 0xFF)       # byte thấp trước
    return bytes(b)

frames = []
frames.append([])                                   # khung rỗng: crc32(b"") = 0
frames.append([0x0000])
frames.append([0xFFFF])
frames.append([0x3231, 0x3433, 0x3635, 0x3837])     # b"12345678" -> 0x9AE0DAAF
frames.append([0x0000] * 16)
frames.append([0xFFFF] * 8)
frames.append(list(range(0, 33)))
frames.append([0x0001, 0x0002])
for n in (2, 3, 5, 7, 8, 9, 15, 16, 17, 31, 32, 33, 64, 100, 255, 256, 257, 300):
    frames.append([rnd.getrandbits(16) for _ in range(n)])
while len(frames) < 60:
    frames.append([rnd.getrandbits(16) for _ in range(rnd.randint(1, 120))])
assert zlib.crc32(words_to_bytes(frames[3])) == 0x9AE0DAAF
assert zlib.crc32(b"") == 0

# định dạng: [số khung] rồi mỗi khung [số từ][các từ][crc32 mong đợi]; đệm 0 đến đúng 8192 dòng (mỗi dòng một từ 32 bit hex)
lines = ["%08x" % len(frames)]
for ws in frames:
    lines.append("%08x" % len(ws))
    lines.extend("%08x" % w for w in ws)
    lines.append("%08x" % zlib.crc32(words_to_bytes(ws)))
assert len(lines) <= 8192
lines.extend(["00000000"] * (8192 - len(lines)))
open(out + "/crc_gold.hex", "w").write("\n".join(lines) + "\n")

# PRBS16: x^16 + x^14 + x^13 + x^11 + 1, Fibonacci dịch phải, seed 0xACE1, chu kỳ 65.535
s = 0xACE1
seq = []
for _ in range(65535):
    seq.append(s)
    fb = (s ^ (s >> 2) ^ (s >> 3) ^ (s >> 5)) & 1
    s = (s >> 1) | (fb << 15)
assert s == 0xACE1 and len(set(seq)) == 65535
open(out + "/prbs16.hex", "w").write("\n".join("%04x" % v for v in seq) + "\n")
PY

# chọn bản RTL: nếu MUTDIR có tệp cùng tên thì dùng bản đó
pick() { local f=$1; if [[ -n ${MUTDIR:-} && -f $MUTDIR/${f:t} ]]; then echo $MUTDIR/${f:t}; else echo $f; fi }

typeset -A SRCS
SRCS[lock_qual]="$HERE/tb_lock_qual.v $(pick $VID/eits_lock_qual.v)"
SRCS[vid_cam_tap]="$HERE/tb_vid_cam_tap.v $(pick $VID/eits_vid_cam_tap.v) $(pick $VID/snn_reset_sync.v) $(pick $CAM/cmos_8_16bit.v)"
SRCS[vid_snap]="$HERE/tb_vid_snap.v $(pick $VID/eits_vid_snap.v) $(pick $VID/eits_vid_sync1.v) $(pick $RTL/eits_vid_csr.v)"
SRCS[vid_pat]="$HERE/tb_vid_pat.v $(pick $VID/eits_vid_pat.v) $(pick $VID/vga_timing.v)"
SRCS[vid_crc]="$HERE/tb_vid_crc.v $(pick $VID/eits_vid_crc.v)"
SRCS[vid_ddr_mon]="$HERE/tb_vid_ddr_mon.v $(pick $VID/eits_vid_ddr_mon.v)"
SRCS[ddr_shell_min]="$HERE/tb_ddr_shell_min.v $(pick $VID/seq_min/eits_ddr3_exact_shell.v) $MOD/unit_gowin_pll.v $MOD/unit_ddr3_core.v"
SRCS[dvi_release]="$HERE/tb_dvi_release.v $(pick $VID/eits_dvi_tx_wrapper_nosclk.v) $MOD/unit_dvi_core.v"
SRCS[dvi_release_pred]="$HERE/tb_dvi_release.v $(pick $SOC/rtl_variants/eits_dvi_tx_wrapper_pred.v) $MOD/unit_dvi_core.v"
SRCS[vid_csr]="$HERE/tb_vid_csr.v $(pick $RTL/eits_vid_csr.v) $(pick $RTL/eits_exts_ahb_slave.v) $(pick $VID/eits_vid_snap.v) $(pick $VID/eits_vid_sync1.v) $(pick $VID/eits_vid_crc.v) $(pick $VID/eits_vid_ddr_mon.v) $(pick $VID/eits_dvi_tx_wrapper_nosclk.v) $(pick $VID/vga_timing.v) $MOD/unit_dvi_core.v"

rc=0
npass=0
nrun=0
for b in $BENCHES; do
  if [[ -z ${SRCS[$b]:-} ]]; then echo "run_vid_unit: unknown bench $b"; rc=2; continue; fi
  top=tb_${b%_pred}                                   # dvi_release_pred dùng chung testbench tb_dvi_release (định nghĩa DVI_PRED)
  defs=(); [[ $b == *_pred ]] && defs=(-DDVI_PRED)
  nrun=$((nrun+1))
  if ! iverilog -g2012 -Wall -Wno-timescale $defs -s $top -o "$OUT/${b}.vvp" ${=SRCS[$b]} > "$OUT/${b}_compile.log" 2>&1; then
    echo "FAIL $b (compile error, see $OUT/${b}_compile.log)"
    rc=2
    continue
  fi
  ( cd "$OUT" && perl -e 'alarm shift; exec @ARGV' $TMO vvp -n ${b}.vvp +VECDIR="$OUT/vec" ${=VID_UNIT_PLUSARGS:-} ) > "$OUT/${b}_run.log" 2>&1
  tag=$(echo $top | tr '[:lower:]' '[:upper:]')
  if grep -q "^$tag: PASS" "$OUT/${b}_run.log"; then
    echo "PASS $b   $(grep "^$tag: PASS" "$OUT/${b}_run.log" | head -1)"
    npass=$((npass+1))
  else
    echo "FAIL $b   $(grep -E "^$tag: FAIL|MISMATCH|ERROR" "$OUT/${b}_run.log" | head -3 | tr '\n' '|')"
    [[ $rc -eq 0 ]] && rc=1
  fi
done
echo "run_vid_unit: $npass/$nrun PASS (out=$OUT)"
exit $rc
