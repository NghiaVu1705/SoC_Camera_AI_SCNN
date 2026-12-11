#!/bin/zsh
# Lint Verilator -Wall của top V2 (eits_soc_top_v2) với các mô hình thay thế IP hãng của sim/models, cho từng bộ tuần tự DDR3.
# Cách dùng: sim/lint_v2.sh [OUTDIR] [shell|min ...]   (OUTDIR dưới /private/tmp hoặc /tmp; mặc định /private/tmp/eits_cc/lint_v2_<stamp>; mặc định cả shell và min)
# In số cảnh báo nằm trong eits_soc_top_v2.v, eits_vid_csr.v và rtl/vid/eits_*.v cho từng biến thể và ghi log đầy đủ ở OUTDIR/lint_<seq>.log.
# Kết quả 08/11/2026 (RTL cuối): thoát 0; chỉ có cảnh báo thông tin SYNCASYNCNET (ddr_cke chỉ ở SHELL, raw_pll_lock, vfb_rst_a, vfb_rst_q: reset dùng cả như dữ liệu, có chủ ý).
set -u
HERE=${0:A:h}
SOC=${HERE:h}
OUT=${1:-/private/tmp/eits_cc/lint_v2_$(date -u +%Y%m%dT%H%M%SZ)}
shift 2>/dev/null
case $OUT in /private/tmp/*|/tmp/*) ;; *) echo "lint_v2: OUTDIR must be under /private/tmp (got $OUT)"; exit 2 ;; esac
SEQS=($@); (( ${#SEQS} )) || SEQS=(shell min)
mkdir -p "$OUT"
cd $SOC || exit 2
MOD=sim/models
SRC=$(ls rtl/*.v | grep -vF -e 'eits_soc_top_v1.v' -e 'rtl/eits_soc_top.v' -e 'eits_neural_pll' -e 'rtl/eits_engine_top.v')
rc=0
for SEQ in $SEQS; do
  [[ -d rtl/vid/seq_$SEQ ]] || { echo "lint_v2: no rtl/vid/seq_$SEQ"; exit 2; }
  verilator --lint-only -Wall -Wno-fatal -Wno-TIMESCALEMOD -Wno-DECLFILENAME -Wno-UNUSEDPARAM --top-module eits_soc_top_v2 -Irtl/cam \
    $MOD/ae350_stub.v $MOD/ddr3_native_model.v $MOD/ddr3_ip_stub.v $MOD/vfb_behav_model.v $MOD/dvi_tx_stub.v $MOD/tmds_pll_stub.v $MOD/v2_pll_stubs.v $MOD/v2_camera_line_sdp.v \
    ${=SRC} rtl/cam/cmos_8_16bit.v rtl/cam/i2c_master_top.v rtl/cam/i2c_master_byte_ctrl.v rtl/cam/i2c_master_bit_ctrl.v rtl/cam/lut_ov5640_rgb565_1280_720.v rtl/cam/ov5640_cfg.v \
    rtl/vid/*.v rtl/vid/seq_$SEQ/*.v rtl_bisect/eits_engine_stub.v > "$OUT/lint_$SEQ.log" 2>&1
  st=$?; (( st != 0 )) && rc=1
  echo "== $SEQ: verilator exit $st; warnings in the new project files:"
  grep "^%Warning" "$OUT/lint_$SEQ.log" | grep -F -e "rtl/eits_soc_top_v2.v" -e "rtl/eits_vid_csr.v" -e "rtl/vid/eits_" | sed 's/:[0-9]*:[0-9]*:/:/' | cut -c1-170
done
exit $rc
