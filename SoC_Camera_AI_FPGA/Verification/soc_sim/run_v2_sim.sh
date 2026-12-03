#!/bin/zsh
# Chạy mô phỏng cấp hệ thống của eits_soc_top_v2 (ảnh V2A = HAS_ENGINE 0, V2B = HAS_ENGINE 1; bộ tuần tự DDR3 SHELL hoặc MIN theo TỆP) bằng iverilog 13 / vvp.
# Mọi đầu ra nằm ở thư mục tạm NGOÀI repo (đối số 1, phải dưới /private/tmp hoặc /tmp; mặc định /private/tmp/eits_cc/v2_sim_<stamp>).
#
# Cách dùng: sim/run_v2_sim.sh [OUTDIR] [mục ...]
#   mục: all          toàn bộ ma trận (26 hàng, bảng dưới), hình học THẬT 1280 x 720
#        quick        cùng ma trận nhưng hình học thu nhỏ 64 x 16 (khoảng 1.009 s CPU tổng cộng; để phát triển testbench và thử đột biến)
#        <cấu hình>/<kịch bản>   một lần chạy, vd v2a_min/boot, v2b_shell/boot, v2a_min/loop (cả hai hàng loop và loop4)
#        <kịch bản>             mọi cấu hình của kịch bản đó trong ma trận
#        <nhãn>                 đúng một hàng, vd v2a_min_calib_timeout (có đuôi _small khi SMALL=1)
#        list         in ma trận rồi thoát
#   cấu hình: v2a_min  v2a_shell  v2b_min  v2b_shell      (V2B dùng ENGINE_MHZ = 80, như ảnh eits_soc_v2b_shell_e80; V2A dùng 25 cho stub)
#   kịch bản: boot loop fault perf cam nordy nordy_to faults stall csr reset pll_real hostile   (xem tb_soc_top_v2.v; calib_timeout và lock_timeout là hai hàng của nordy_to;
#            loop4 không phải tên kịch bản: hàng đó (nhãn v2a_min_loop4) thuộc kịch bản loop; hostile = boot với VFB lái wr_data_end = 1 trong lúc reset, kỳ vọng PASS sau khi sửa D2)
# Biến môi trường:
#   SMALL=1          hình học thu nhỏ cho mọi mục (như quick)
#   JOBS=N           số lần chạy song song (mặc định 4)
#   RUN_TIMEOUT=S    giây TƯỜNG (wall) tối đa của một lần vvp (mặc định 3000); quá hạn tính là FAIL. CPU của mỗi lần chạy thật <= 21 phút (hàng cam, bảng dưới) nhưng thời gian tường
#                    gấp 1 - 3 lần khi máy đang bận, nên 900 s không đủ cho hình học thật
#   MUTDIR=thư_mục   thư mục chứa các bản RTL bị đột biến: tệp nào trùng basename với tệp RTL trong danh sách thì được dùng thay (chỉ cho thử đột biến,
#                    giống sim/run_vid_unit.sh); thư mục này nằm NGOÀI repo
#   KEEP_VVP=1       giữ tệp tb.vvp sau khi chạy
#   VVP_ARGS=...     đối số thêm cho vvp (vd +HOSTILE: VFB lái wr_data_end = 1 trong lúc reset, áp được cho kịch bản bất kỳ; boot với điều kiện này chính là hai hàng hostile của ma trận và PASS sau khi sửa D2)
# Mỗi lần chạy ghi OUTDIR/<nhãn>/{compile.log,run.log,result.txt}; cuối cùng in bảng tóm tắt và "run_v2_sim: N/M PASS". Mã thoát 0 khi tất cả PASS, 1 nếu có FAIL (kể cả COMPILE-FAIL), 2 nếu OUTDIR sai hoặc không có mục nào khớp.
#
# Ma trận ĐO ngày 08/11/2026 (RTL cuối, 26 hàng chạy bằng hai lần gọi 8 + 18 hàng; hình học thật; iverilog 13 / vvp trên một máy 10 lõi dùng chung; "ms" = thời gian mô phỏng, CPU = cpu_user của vvp (phụ thuộc tải máy), kiểm = số lệnh chk):
#   boot      4 cấu hình        38,9 ms  CPU   304-336 s  182-187 kiểm  PLL chính khoá 2 ms (thanh màu hiện ra trước RUN), tới khung PRBS đầu tiên đầy đủ
#   hostile   min, shell        38,9 ms  CPU   316-332 s  182-184 kiểm  boot với VFB lái wr_data_end = 1 trong lúc reset (D2)
#   loop      5 hàng       54,2-70,9 ms  CPU   472-656 s    33-43 kiểm  4 cấu hình: IGN_FRAMES co lại còn 2 (thật: 4) để có hai lần so sánh vòng (54,2 ms, CPU 472-496 s, 40-43 kiểm); loop4 (v2a_min): IGN_FRAMES = 4 (giá trị thật của ảnh), lần so sánh vòng đầu tiên (70,9 ms, CPU 656 s, 33 kiểm)
#   fault     v2a_min           55,8 ms  CPU       493 s       63 kiểm  tiêm lỗi 1 bit trong VFB, cờ FIFO, CLR, từng cờ đơn lẻ
#   perf      v2a_min           24,3 ms  CPU       192 s       92 kiểm  WIN_LOG2 = 16 (thật: 26); đường cờ giao thức; lưu lượng không đối xứng
#   cam       v2a_min          127,5 ms  CPU      1249 s       62 kiểm  camera thật (SCCB ~21 ms), DDR3 hiệu chỉnh 25 ms (camera sẵn sàng trước RUN), rồi các phép đổi nguồn VFB srcsw_
#   nordy     min, shell        38,9 ms  CPU   259-276 s       37 kiểm  DDR3 không bao giờ sẵn sàng
#   nordy_to  2 hàng             5,5 ms  CPU     15-21 s       28 kiểm  hết giờ co lại (-DEITS_MIN_SCALE): calib_timeout và lock_timeout
#   faults    min, shell   58,4-73,2 ms  CPU   494-662 s       54 kiểm  pll_stop, ddr_rst, mất hiệu chỉnh, mất khoá PLL TMDS và PLL chính
#   stall     v2a_min           23,3 ms  CPU       183 s       23 kiểm  DDR3 ngừng nhận lệnh 100 us giữa khung
#   csr       v2a_min           20,9 ms  CPU       164 s      262 kiểm  giao thức bus slot VID, bốn miền clock chết
#   reset     min, shell   25,0-58,3 ms  CPU   175-495 s       55 kiểm  nút reset giữa chừng rồi khởi động lại tới RUN
#   pll_real  min, shell        19,9 ms  CPU     77-81 s       82 kiểm  thời gian khoá PLL dài như PLL_INIT: PLL chính 13 ms (MAIN_LOCK_CYC = 650000, số ước tính cũ; pll_init.v cho >= 15,73 ms), PLL TMDS 15,78 ms (TMDS_LOCK_CYC = 789000); chưa đo trên board
# TỔNG: 26 lần chạy, 2317 kiểm, CPU 9339 s (2,6 giờ), PASS 26
# CPU: ~3 s mỗi ms mô phỏng khi chưa có video, ~9 s mỗi ms khi chuỗi video chạy (~145 s cho một khung 16,7 ms; chi phí theo số lần thức của tiến trình mô phỏng, không theo hình học);
# chuỗi engine V2B tốn ~33 s CPU mỗi ms nên testbench dừng clock engine (u_pll_neural.clk_en = 0) sau khi kiểm khe engine. Bản quick (64 x 16): 26 lần chạy, 2.312 kiểm, ~1.009 s CPU tổng (đo 08/11).
# Các mô hình thay thế IP hãng KHÔNG phải IP thật: kết quả chứng minh keo nối của dự án, không chứng minh DDR3/VFB/DVI/PLL thật, định thời, hay board.
set -u
HERE=${0:A:h}
SOC=${HERE:h}                      # hardware/fpga/soc
REPO=${SOC:h:h:h}
RTL=$SOC/rtl
VID=$RTL/vid
CAM=$RTL/cam
MOD=$HERE/models
FRZ=$REPO/hardware/fpga/rtl       # RTL đóng băng của engine (V2B)
TB=$HERE/tb_soc_top_v2.v
JOBS=${JOBS:-4}
RUN_TIMEOUT=${RUN_TIMEOUT:-3000}
MUTDIR=${MUTDIR:-}

# ---------------------------------------------------------------- ma trận: cấu hình|kịch bản|nhãn|tham số -P (cách nhau bằng khoảng trắng)|timeout mô phỏng (ms)|định nghĩa -D (hoặc "-")
matrix() {
  local small=$1 sfx="" S=""
  if [[ $small == 1 ]]; then sfx="_small"; S="SMALL=1 CAM_VACT=8 "; fi
  local c
  # các lần chạy dài nhất đứng đầu để xargs -P xếp lịch tốt hơn
  echo "v2a_min|cam|v2a_min_cam$sfx|${S}MAIN_LOCK_CYC=1000 TMDS_LOCK_CYC=330000 CALIB_CYC=2500000 CAM_OFF=0|140|-"
  echo "v2a_min|loop|v2a_min_loop4$sfx|${S}MAIN_LOCK_CYC=1000 IGN_FRAMES=4|140|-"
  for c in v2a_min v2a_shell v2b_min v2b_shell; do
    echo "$c|boot|${c}_boot$sfx|${S}MAIN_LOCK_CYC=100000|120|-"
  done
  for c in v2a_min v2a_shell v2b_min v2b_shell; do
    echo "$c|loop|${c}_loop$sfx|${S}MAIN_LOCK_CYC=1000 IGN_FRAMES=2|120|-"
  done
  echo "v2a_min|fault|v2a_min_fault$sfx|${S}MAIN_LOCK_CYC=1000 IGN_FRAMES=2|120|-"
  echo "v2a_min|perf|v2a_min_perf$sfx|${S}MAIN_LOCK_CYC=1000 WIN_LOG2=16|60|-"
  echo "v2a_min|nordy|v2a_min_nordy$sfx|${S}NEVER_READY=1 MAIN_LOCK_CYC=1000|80|-"
  echo "v2a_shell|nordy|v2a_shell_nordy$sfx|${S}NEVER_READY=1 MAIN_LOCK_CYC=1000|80|-"
  echo "v2a_min|nordy_to|v2a_min_calib_timeout$sfx|${S}NEVER_READY=1 MAIN_LOCK_CYC=1000|40|-DEITS_MIN_SCALE"
  echo "v2a_min|nordy_to|v2a_min_lock_timeout$sfx|${S}NEVER_READY=1 MAIN_LOCK_CYC=20000|40|-DEITS_MIN_SCALE"
  echo "v2a_min|faults|v2a_min_faults$sfx|${S}MAIN_LOCK_CYC=1000|220|-"
  echo "v2a_shell|faults|v2a_shell_faults$sfx|${S}MAIN_LOCK_CYC=1000|220|-"
  echo "v2a_min|stall|v2a_min_stall$sfx|${S}MAIN_LOCK_CYC=1000|80|-"
  echo "v2a_min|csr|v2a_min_csr$sfx|${S}MAIN_LOCK_CYC=1000 CAM_OFF=0|60|-"
  echo "v2a_min|reset|v2a_min_reset$sfx|${S}MAIN_LOCK_CYC=1000|60|-"
  echo "v2a_shell|reset|v2a_shell_reset$sfx|${S}MAIN_LOCK_CYC=1000|60|-"
  echo "v2a_min|pll_real|v2a_min_pll_real$sfx|${S}MAIN_LOCK_CYC=650000 TMDS_LOCK_CYC=789000|120|-"
  echo "v2a_shell|pll_real|v2a_shell_pll_real$sfx|${S}MAIN_LOCK_CYC=650000 TMDS_LOCK_CYC=789000|120|-"
  echo "v2a_min|hostile|v2a_min_hostile$sfx|${S}MAIN_LOCK_CYC=100000|120|-"
  echo "v2a_shell|hostile|v2a_shell_hostile$sfx|${S}MAIN_LOCK_CYC=100000|120|-"
}

# ---------------------------------------------------------------- một lần chạy (gọi bằng: run_v2_sim.sh --job OUT cấu_hình kịch_bản nhãn "tham số" timeout_ms định_nghĩa)
if [[ ${1:-} == --job ]]; then
  OUT=$2; CFG=$3; SCEN=$4; LABEL=$5; PARAMS=$6; TMO=$7; EXTRADEFS=${8:--}
  D=$OUT/$LABEL
  mkdir -p "$D"
  case $CFG in
    v2a_min)   HE=0; SM=1; ENGMHZ=25;;
    v2a_shell) HE=0; SM=0; ENGMHZ=25;;
    v2b_min)   HE=1; SM=1; ENGMHZ=80;;
    v2b_shell) HE=1; SM=0; ENGMHZ=80;;
    *) echo "cấu hình không có: $CFG" > "$D/result.txt"; exit 2;;
  esac
  seq=shell; defs=(); [[ $SM == 1 ]] && { seq=min; defs=(-DEITS_SEQ_MIN); }
  [[ $EXTRADEFS != - ]] && defs+=(${=EXTRADEFS})
  files=(
    $MOD/ae350_stub.v $MOD/eits_cam_dvp_model.v $MOD/eits_cam_sccb_model.v
    $MOD/ddr3_native_model.v $MOD/ddr3_ip_stub.v $MOD/vfb_behav_model.v $MOD/dvi_tx_stub.v $MOD/tmds_pll_stub.v $MOD/v2_pll_stubs.v $MOD/v2_camera_line_sdp.v
  )
  # RTL tích hợp: như luồng build (rtl/*.v trừ top V0/V1 và, tuỳ ảnh, engine; rtl/vid/*.v; đúng MỘT thư mục bộ tuần tự)
  for f in $RTL/*.v; do
    case ${f:t} in
      eits_soc_top_v1.v|eits_soc_top.v) ;;
      eits_neural_pll.v|eits_neural_pll_mod.v) ;;       # thay bằng mô hình EITS_NEURAL_PLL của models/v2_pll_stubs.v (PLL_ADV thật không mô phỏng được)
      eits_engine_top.v) [[ $HE == 1 ]] && files+=($f);;
      *) files+=($f);;
    esac
  done
  files+=($CAM/cmos_8_16bit.v $CAM/i2c_master_top.v $CAM/i2c_master_byte_ctrl.v $CAM/i2c_master_bit_ctrl.v $CAM/lut_ov5640_rgb565_1280_720.v $CAM/ov5640_cfg.v)
  files+=($VID/*.v(N) $VID/seq_$seq/*.v(N))
  if [[ $HE == 1 ]]; then
    files+=($FRZ/eits_compute_array.v $FRZ/eits_mac_pe.v $FRZ/eits_dot16.v $FRZ/eits_requant_lane.v)
  else
    files+=($SOC/rtl_bisect/eits_engine_stub.v)
  fi
  # thay bằng bản đột biến nếu có
  if [[ -n $MUTDIR ]]; then
    typeset -a f2; f2=()
    for f in $files; do
      if [[ -f $MUTDIR/${f:t} ]]; then f2+=($MUTDIR/${f:t}); echo "MUTANT file used: $MUTDIR/${f:t}" >> "$D/compile.log"; else f2+=($f); fi
    done
    files=($f2)
  fi
  popts=(-Ptb_soc_top_v2.HAS_ENGINE=$HE -Ptb_soc_top_v2.SEQ_MIN=$SM -Ptb_soc_top_v2.ENG_MHZ=$ENGMHZ -Ptb_soc_top_v2.TIMEOUT_MS=$TMO)
  for kv in ${=PARAMS}; do popts+=(-Ptb_soc_top_v2.$kv); done
  iverilog -g2012 -Wno-timescale -I"$CAM" -s tb_soc_top_v2 $defs $popts -o "$D/tb.vvp" "$TB" $files >> "$D/compile.log" 2>&1
  if (( $? != 0 )); then echo "COMPILE-FAIL $LABEL" > "$D/result.txt"; echo "COMPILE-FAIL $LABEL (xem $D/compile.log)"; exit 2; fi
  TIMEFMT='cpu_user=%U cpu_sys=%S wall=%E'
  t0=$SECONDS
  ( cd "$D" && time perl -e 'alarm shift; exec @ARGV' $RUN_TIMEOUT vvp -n tb.vvp +SCEN=$SCEN ${=VVP_ARGS:-} ) > "$D/run.log" 2> "$D/time.log"
  rc=$?
  t1=$((SECONDS - t0))
  line=$(grep -h 'TB_SOC_TOP_V2\[' "$D/run.log" | tail -1)
  endt=$(grep -h '^INFO end of scenario' "$D/run.log" | tail -1)
  if [[ -z $line ]]; then
    reason="no verdict line"; (( rc == 142 || rc == 14 )) && reason="TIMEOUT after ${RUN_TIMEOUT} s"
    grep -q 'watchdog' "$D/run.log" && reason="simulation watchdog"
    echo "FAIL $LABEL: $reason (rc=$rc, ${t1} s wall)" > "$D/result.txt"
  else
    echo "$line | ${t1} s wall | $(tail -1 "$D/time.log") | $endt" > "$D/result.txt"
  fi
  [[ ${KEEP_VVP:-0} == 1 ]] || rm -f "$D/tb.vvp"
  cat "$D/result.txt"
  exit 0
fi

# ---------------------------------------------------------------- lựa chọn mục
if [[ ${1:-} == list ]]; then matrix 0; matrix 1; exit 0; fi       # "sim/run_v2_sim.sh list" không cần OUTDIR
OUT=${1:-/private/tmp/eits_cc/v2_sim_$(date -u +%Y%m%dT%H%M%SZ)}
shift 2>/dev/null
case $OUT in
  /private/tmp/*|/tmp/*) ;;
  *) echo "run_v2_sim: OUTDIR phải nằm dưới /private/tmp hoặc /tmp (nhận $OUT)"; exit 2;;
esac
mkdir -p "$OUT"
SMALLALL=${SMALL:-0}
typeset -a sel
if (( $# == 0 )); then set -- all; fi
typeset -a lines
for w in "$@"; do
  case $w in
    list)  matrix 0; matrix 1; exit 0;;
    all)   lines+=("${(@f)$(matrix $SMALLALL)}");;
    quick) lines+=("${(@f)$(matrix 1)}");;
    */*)   c=${w%%/*}; s=${w##*/}
           for l in "${(@f)$(matrix $SMALLALL)}"; do
             [[ ${l%%|*} == $c && $(echo $l | cut -d'|' -f2) == $s ]] && lines+=("$l")
           done;;
    *)     for l in "${(@f)$(matrix $SMALLALL)}"; do
             [[ $(echo $l | cut -d'|' -f2) == $w || $(echo $l | cut -d'|' -f3) == $w ]] && lines+=("$l")
           done;;
  esac
done
if (( ${#lines} == 0 )); then echo "run_v2_sim: không có mục nào khớp"; exit 2; fi

# ---------------------------------------------------------------- chạy song song bằng xargs -P
jobs_nul=$OUT/jobs.nul
: > "$jobs_nul"
for l in $lines; do
  c=$(echo $l | cut -d'|' -f1); s=$(echo $l | cut -d'|' -f2); lb=$(echo $l | cut -d'|' -f3); p=$(echo $l | cut -d'|' -f4); t=$(echo $l | cut -d'|' -f5); df=$(echo $l | cut -d'|' -f6)
  rm -rf "$OUT/$lb"
  printf '%s\0' "${0:A}" --job "$OUT" "$c" "$s" "$lb" "$p" "$t" "$df" >> "$jobs_nul"
done
echo "run_v2_sim: ${#lines} lần chạy, song song $JOBS, timeout ${RUN_TIMEOUT} s mỗi lần, OUT=$OUT${MUTDIR:+, MUTDIR=$MUTDIR}"
export OUT RUN_TIMEOUT MUTDIR KEEP_VVP JOBS VVP_ARGS
xargs -0 -n 9 -P $JOBS zsh < "$jobs_nul"
rc=0; npass=0; ntot=0
for l in $lines; do
  lb=$(echo $l | cut -d'|' -f3)
  ntot=$((ntot + 1))
  r=$OUT/$lb/result.txt
  if [[ -f $r ]] && grep -q ': PASS' "$r"; then npass=$((npass + 1)); else rc=1; fi
done
echo "---- summary ($OUT)"
for l in $lines; do
  lb=$(echo $l | cut -d'|' -f3)
  echo "  $lb: $(cat $OUT/$lb/result.txt 2>/dev/null || echo 'no result')"
done
echo "run_v2_sim: $npass/$ntot PASS"
exit $rc
