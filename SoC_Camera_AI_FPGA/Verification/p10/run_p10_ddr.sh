#!/bin/zsh
# Independent native-UI DDR testbench runner (Verification Plan VM-02b).
# Usage: run_p10_ddr.sh <OUTDIR> [mode]
#   mode: full (default)  every group G1..G9 as its own simulation (two at a time), G9 = 3 seeds x 700 000 UI cycles; aggregated verdict
#         quick           one simulation, all groups at SCALE=1 (what run_p10_tb.sh ddr does)
#         inj             G10 sensitivity campaign: black-box fault injections, each must be detected by a named check
#         g1..g9          one group (e.g. g3)
# The closure is taken from the DDRF array of run_p10_tb.sh.  Verdict line last: TB_P10_DDRNAT: PASS checks=N errors=0 | FAIL ...
# (inj mode: TB_P10_DDRSENS: PASS detected=N/N | FAIL ...).  Exit status = verdict.  Build products and logs go to OUTDIR only.
set -u
HERE=${0:A:h}
SRC=${HERE:h:h}/src/rtl_p10
MODELS=${HERE:h}/soc_sim/models
OUT=${1:?usage: run_p10_ddr.sh <OUTDIR> [full|quick|inj|g1..g9]}
MODE=${2:-full}
mkdir -p "$OUT" || exit 2
eval "$(awk '/^DDRF=\(/{f=1} f{print} f && /\)[[:space:]]*$/{exit}' "$HERE/run_p10_tb.sh")"
(( ${#DDRF} > 0 )) || { echo "TB_P10_DDRNAT: FAIL no DDRF closure found in run_p10_tb.sh"; exit 2; }
VVP="$OUT/tb_p10_ddr.vvp"
iverilog -g2012 -Wall -Wno-timescale -s tb_p10_ddr -o "$VVP" "$HERE/tb_p10_ddr.v" "${DDRF[@]}" > "$OUT/compile.log" 2>&1
rc=$?
if [[ $rc -ne 0 ]]; then
  echo "COMPILE_FAIL rc=$rc (log $OUT/compile.log)"; echo "TB_P10_DDRNAT: FAIL compile"; exit 1
fi
[[ -s "$OUT/compile.log" ]] && echo "compile warnings: $(wc -l < "$OUT/compile.log") lines (see $OUT/compile.log)"

run_sim() {        # name, plusargs...
  local name=$1; shift
  ( cd "$OUT" && vvp -n "$VVP" "$@" ) > "$OUT/$name.log" 2>&1
  echo $? > "$OUT/$name.rc"
}
run_pool() {       # file with one shell command per line; at most two run at a time; returns when all have finished
  local -a pids=() alive=()
  local line p
  while IFS= read -r line; do
    while (( ${#pids} >= 2 )); do
      alive=()
      for p in $pids; do kill -0 $p 2>/dev/null && alive+=($p); done
      pids=($alive)
      (( ${#pids} >= 2 )) && sleep 2
    done
    zsh -c "$line" &
    pids+=($!)
  done < "$1"
  wait
}
verdict_of() {     # log -> "PASS checks=N errors=0" | "FAIL checks=N errors=M ..." | NO_VERDICT
  grep -E "^TB_P10_DDRNAT: (PASS|FAIL) checks=" "$1" | tail -1 | sed 's/^TB_P10_DDRNAT: //'
}

case $MODE in
  quick)
    run_sim quick
    line=$(verdict_of "$OUT/quick.log"); rcq=$(cat "$OUT/quick.rc")
    grep -E "^(MEAS|INFO soak|TB_P10_DDRNAT: group|TB_P10_DDRNAT: failed check)" "$OUT/quick.log"
    echo "quick: rc=$rcq ${line:-NO_VERDICT}"
    if [[ $rcq -eq 0 && $line == PASS* ]]; then echo "TB_P10_DDRNAT: $line"; exit 0; fi
    echo "TB_P10_DDRNAT: FAIL ${line:-NO_VERDICT}"; exit 1 ;;
  g[1-9])
    gn=${MODE#g}
    typeset -A GM=( 1 402 2 4 3 8 4 10 5 20 6 40 7 80 8 100 9 200 )
    run_sim $MODE +GM=${GM[$gn]} +SCALE=1
    line=$(verdict_of "$OUT/$MODE.log"); rcq=$(cat "$OUT/$MODE.rc")
    grep -E "^(MEAS|INFO soak|TB_P10_DDRNAT: group|TB_P10_DDRNAT: failed check)" "$OUT/$MODE.log"
    echo "$MODE: rc=$rcq ${line:-NO_VERDICT}"
    if [[ $rcq -eq 0 && $line == PASS* ]]; then echo "TB_P10_DDRNAT: $line"; exit 0; fi
    echo "TB_P10_DDRNAT: FAIL ${line:-NO_VERDICT}"; exit 1 ;;
  inj)
    # id  name  plusargs
    typeset -a INJ=(
      "1|mask_inverted|+INJ=1 +GM=2 +G1SEL=1"
      "2|mask_zero|+INJ=2 +GM=2 +G1SEL=1"
      "3|cmd_codes_swapped|+INJ=3 +GM=2 +G1SEL=1 +WD=60000"
      "4|addr_bit3_flipped|+INJ=4 +GM=2 +G1SEL=1 +WD=60000"
      "5|addr_bit10_flipped|+INJ=5 +GM=2 +G1SEL=1 +WD=60000"
      "6|read_beat_dropped|+INJ=6 +INJA=20 +GM=2 +G1SEL=1 +WD=60000"
      "7|read_beat_duplicated|+INJ=7 +INJA=20 +GM=2 +G1SEL=1 +WD=60000"
      "8|read_beats_reordered|+INJ=8 +INJA=700 +GM=2 +G1SEL=1 +WD=60000"
      "9|read_data_without_command|+INJ=9 +INJB=200 +GM=2 +G1SEL=1 +WD=60000"
      "10|ddr_ready_low_forever|+INJ=10 +INJB=300 +GM=2 +G1SEL=1 +WD=60000"
      "11|write_data_bit_flipped|+INJ=11 +INJA=20 +GM=2 +G1SEL=1"
      "12|write_command_dropped|+INJ=12 +INJA=20 +GM=2 +G1SEL=1 +WD=60000"
      "13|write_command_duplicated|+INJ=13 +INJA=20 +GM=2 +G1SEL=1 +WD=60000"
      "14|wr_data_end_low|+INJ=14 +GM=2 +G1SEL=1"
      "15|mi_burst_low|+INJ=15 +GM=2 +G1SEL=1"
      "16|extra_read_command|+INJ=16 +INJB=300 +GM=2 +G1SEL=1 +WD=60000"
      "17|dut_reset_glitch|+INJ=17 +INJB=150 +GM=2 +G1SEL=1 +WD=60000"
      "18|read_data_bit_flipped|+INJ=18 +INJA=30 +GM=2 +G1SEL=1"
      "19|command_dropped_before_accept|+INJ=19 +INJB=200 +GM=2 +G1SEL=1 +WD=60000"
      "20|memory_bit_flip_64_beats|+INJ=20 +INJA=0 +INJB=700 +GM=2 +G1SEL=1"
      "21|write_data_swapped|+INJ=21 +INJA=20 +GM=2 +G1SEL=1"
      "22|model_stops_returning_reads|+INJ=22 +INJB=300 +GM=2 +G1SEL=1 +WD=60000"
      "23|model_read_return_without_command|+INJ=23 +INJB=300 +GM=2 +G1SEL=1"
      "101|vfb_read_data_bit_flipped|+INJ=101 +INJA=30 +GM=2 +G1SEL=1"
      "102|ahb_hrdata_halves_swapped|+INJ=102 +GM=2 +G1SEL=8"
      "103|dma_read_data_bit_flipped|+INJ=103 +INJA=10 +GM=2 +G1SEL=4"
      "104|dma_ld_last_inverted|+INJ=104 +INJA=0 +GM=2 +G1SEL=4"
      "106|vfb_rd_data_end_low|+INJ=106 +GM=2 +G1SEL=1"
      "107|frame_pixel_corrupted_in_vfb_read_path|+INJ=101 +INJA=100 +GM=4 +G2SEL=1 +WD=700000"
      "201|arb_mask_inverted|+INJ=202 +GM=400"
      "202|arb_cmd_codes_swapped|+INJ=203 +GM=400 +WD=300000"
      "203|arb_read_beat_dropped|+INJ=206 +INJA=40 +GM=400 +WD=300000"
      "211|arb_rsp_tag_corrupted|+INJ=211 +GM=400"
      "212|arb_rdata_tag_corrupted|+INJ=212 +GM=400"
      "213|arb_rdata_last_inverted|+INJ=213 +GM=400"
      "214|arb_completion_lost|+INJ=214 +GM=400 +WD=300000"
      "109|vfb_write_mask_nonzero|+INJ=109 +GM=4 +G2SEL=1 +WD=700000"
      "108|frame_memory_bit_flip|+INJ=20 +INJA=100 +INJB=150000 +GM=4 +G2SEL=1 +WD=700000"
    )
    : > "$OUT/inj_summary.txt"
    # run two at a time
    rm -f "$OUT"/inj_*.rc
    jobs_txt="$OUT/inj_jobs.txt"; : > "$jobs_txt"
    for e in "${INJ[@]}"; do
      id=${e%%|*}; rest=${e#*|}; name=${rest%%|*}; args=${rest#*|}
      echo "( cd '$OUT' && vvp -n '$VVP' ${=args} > '$OUT/inj_$id.log' 2>&1 ; echo \$? > '$OUT/inj_$id.rc' )" >> "$jobs_txt"
    done
    run_pool "$jobs_txt"
    det=0; tot=0
    for e in "${INJ[@]}"; do
      id=${e%%|*}; rest=${e#*|}; name=${rest%%|*}
      tot=$((tot+1))
      line=$(verdict_of "$OUT/inj_$id.log")
      first=$(grep -E "^TB_P10_DDRNAT: MISMATCH" "$OUT/inj_$id.log" | head -1 | awk '{print $3}')
      failed=$(grep -E "^TB_P10_DDRNAT: failed check" "$OUT/inj_$id.log" | awk '{print $4}' | tr '\n' ',' )
      if [[ $line == FAIL* ]]; then det=$((det+1)); res=DETECTED; else res=MISSED; fi
      printf "INJ %-4s %-42s %-8s first=%-14s checks=%s\n" "$id" "$name" "$res" "${first:--}" "${failed:--}" | tee -a "$OUT/inj_summary.txt"
    done
    echo "sensitivity: $det of $tot injections detected"
    if [[ $det -eq $tot ]]; then echo "TB_P10_DDRSENS: PASS detected=$det/$tot"; exit 0; fi
    echo "TB_P10_DDRSENS: FAIL detected=$det/$tot"; exit 1 ;;
  full)
    # name | plusargs
    typeset -a JOBS=(
      "g1|+GM=402 +SCALE=1"
      "g2|+GM=4 +G2SEL=7"
      "g3|+GM=8 +SCALE=2"
      "g4|+GM=10 +SCALE=2"
      "g5|+GM=20 +SCALE=2"
      "g6|+GM=40"
      "g7|+GM=80 +SCALE=2"
      "g8|+GM=100"
      "g9_s1|+GM=200 +SEED=1 +SOAK=700000"
      "g9_s2|+GM=200 +SEED=2 +SOAK=700000"
      "g9_s3|+GM=200 +SEED=3 +SOAK=700000"
    )
    jobs_txt="$OUT/full_jobs.txt"; : > "$jobs_txt"
    for e in "${JOBS[@]}"; do
      name=${e%%|*}; args=${e#*|}
      echo "( cd '$OUT' && vvp -n '$VVP' ${=args} > '$OUT/$name.log' 2>&1 ; echo \$? > '$OUT/$name.rc' )" >> "$jobs_txt"
    done
    run_pool "$jobs_txt"
    tot_checks=0; tot_err=0; bad=0
    : > "$OUT/measurements.txt"
    for e in "${JOBS[@]}"; do
      name=${e%%|*}
      line=$(verdict_of "$OUT/$name.log"); rcq=$(cat "$OUT/$name.rc" 2>/dev/null || echo 99)
      n=$(echo "$line" | sed -n 's/.*checks=\([0-9]*\).*/\1/p'); er=$(echo "$line" | sed -n 's/.*errors=\([0-9]*\).*/\1/p')
      [[ -z $n ]] && n=0; [[ -z $er ]] && er=1
      tot_checks=$((tot_checks+n)); tot_err=$((tot_err+er))
      [[ $line == PASS* && $rcq -eq 0 ]] || bad=$((bad+1))
      echo "$name: rc=$rcq ${line:-NO_VERDICT}   (log $OUT/$name.log)"
      grep -E "^(MEAS|INFO soak)" "$OUT/$name.log" >> "$OUT/measurements.txt"
      grep -E "^TB_P10_DDRNAT: (group|failed check)" "$OUT/$name.log" | sed "s/^/  [$name] /"
    done
    echo "measurements: $OUT/measurements.txt ($(wc -l < "$OUT/measurements.txt") lines)"
    if [[ $bad -eq 0 && $tot_err -eq 0 ]]; then echo "TB_P10_DDRNAT: PASS checks=$tot_checks errors=0"; exit 0; fi
    echo "TB_P10_DDRNAT: FAIL checks=$tot_checks errors=$tot_err jobs_failed=$bad"; exit 1 ;;
  *) echo "usage: $0 <OUTDIR> [full|quick|inj|g1..g9]"; exit 2 ;;
esac
