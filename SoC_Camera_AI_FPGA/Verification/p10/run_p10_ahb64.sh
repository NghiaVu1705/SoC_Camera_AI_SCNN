#!/bin/zsh
# Independent DV runner for the AHB64 CPU window and its 50/100 MHz clock-domain crossing (Verification Plan VM-02c, lane V2).
#
# usage: run_p10_ahb64.sh [--quick | --volume | --mutants | --matrix] <OUTDIR>
#
#   (no option)  standard regression: the TB (all groups A1..A7) for ten clock-ratio / phase / drift variants.  Verilator
#                (--binary --timing) runs the full-size variants; two short Icarus runs (nominal and unrelated ratio) must print
#                the same verdict and check counts as the Verilator runs of the same plusargs (same TB, two simulators).
#   --quick      Icarus only, reduced counts (SCALE=8, no volume): three variants, a few minutes on a quiet machine.
#   --volume     A7 only, Verilator: one million AHB transfers in total (250k each in two drifting-ratio variants, 21.7/9.3 with
#                drift and the fixed unrelated ratio 20.0/13.7); every read is compared with the shadow, every write is checked on the native UI.
#   --mutants    A8 sensitivity: the black-box fault-injection shims of the TB (+INJ=<n>, between master and DUT, DUT outputs and
#                master, DUT and DDR model) are switched on one at a time; every injection must make the TB FAIL, the first failing
#                check is printed.  Baseline (INJ=0) must PASS.  Icarus (the X injections are invisible to a two-state simulator).
#   --matrix     the same injections without stopping at the first failure (plus extra group combinations): which checks each
#                injection trips, and the list of checks that passed in the baseline but were never tripped by any injection.
#
# All build products and logs go to <OUTDIR> (never into the package).  At most two simulations run concurrently.
# env:  EITS_FPGA_ROOT   package SoC_Camera_AI_FPGA (default: two levels above this file)
#       P10_AHB_REUSE=1        reuse the Verilator binary <OUTDIR>/vl/Vtb when it is newer than the TB and the DUT files
#       P10_AHB_REPORT_ONLY=1  no build, no run: print the verdict lines and measurements of the logs already in <OUTDIR>
#       P10_AHB_SIM      verilator (default if installed) | iverilog        simulator of the standard / volume runs
#       P10_AHB_SCALE    percent of the random counts (default 100)       P10_AHB_NXFER  A7 transfers per variant (default 100000)
#       P10_AHB_A6US     simulated microseconds of the contention run (default 300)
# Last line = verdict.  Exit 0 PASS, 1 FAIL, 2 build problem, 4 BLOCKED (tool missing).
set -u
HERE=${0:A:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
SRC="$ROOT/src/rtl_p10"
MODELS="$ROOT/Verification/soc_sim/models"
MODE=std
case ${1:-} in --quick) MODE=quick; shift ;; --volume) MODE=volume; shift ;; --mutants) MODE=mutants; shift ;; --matrix) MODE=matrix; shift ;; esac
(( $# >= 1 )) || { print -u2 "usage: $0 [--quick|--volume|--mutants|--matrix] <OUTDIR>"; exit 64; }
mkdir -p "$1" || { echo "p10_ahb64: FAIL cannot create $1"; exit 2; }
OUT=${1:A}
PKG=${ROOT:h:A}
case "$OUT" in "$PKG"|"$PKG"/*) echo "p10_ahb64: FAIL refusing to write inside the package: $OUT"; exit 2 ;; esac
for t in iverilog vvp; do (( $+commands[$t] )) || { echo "p10_ahb64: BLOCKED: $t not found in PATH"; exit 4; }; done
SIM=${P10_AHB_SIM:-verilator}
if [[ $SIM == verilator ]] && ! (( $+commands[verilator] )); then
  echo "p10_ahb64: NOTE verilator not found, using Icarus (slow: reduced counts)"; SIM=iverilog
fi
[[ $MODE == mutants || $MODE == matrix || $MODE == quick ]] && SIM=iverilog
SCALE=${P10_AHB_SCALE:-100}; NXFER=${P10_AHB_NXFER:-100000}; A6US=${P10_AHB_A6US:-300}
if [[ $SIM == iverilog && $MODE == std ]]; then SCALE=${P10_AHB_SCALE:-25}; NXFER=${P10_AHB_NXFER:-8000}; A6US=${P10_AHB_A6US:-150}; fi
[[ $MODE == quick ]] && { SCALE=8; NXFER=0; A6US=60; }

# DUT closure = the DDRF list of Verification/p10/run_p10_tb.sh (subsystem, arbiter + helpers, dma, fifo, ahb64_bridge, cdc_sync,
# unmodified ddr3_native_model and vfb_behav_model, eits_vid_ddr_mon)
TB="$HERE/tb_p10_ahb64.v"
DDRF=( "$SRC/eits_p10_ddr_subsys.v" "$SRC/eits_p10_ddr_arb.v" "$SRC/eits_p10_ddr_ctx.v" "$SRC/eits_p10_ddr_dataq.v"
       "$SRC/eits_p10_ddr_wstage.v" "$SRC/eits_p10_dma.v" "$SRC/eits_p10_fifo.v" "$SRC/eits_p10_ahb64_bridge.v"
       "$SRC/eits_p10_cdc_sync.v" "$MODELS/ddr3_native_model.v" "$MODELS/vfb_behav_model.v" "$SRC/../rtl_soc/vid/eits_vid_ddr_mon.v" )
for f in "$TB" "${DDRF[@]}"; do [[ -r $f ]] || { echo "p10_ahb64: BLOCKED: $f missing"; exit 4; }; done
REPORT_ONLY=${P10_AHB_REPORT_ONLY:-0}
if [[ $REPORT_ONLY != 1 ]]; then rm -f "$OUT"/rc_*.txt(N) "$OUT"/*.log(N) "$OUT"/summary.txt(N); fi      # no verdict of an earlier run may be mistaken for this one

IVV="$OUT/tb_iv.vvp"
build_iv() {
  iverilog -g2012 -Wall -Wno-timescale -s tb_p10_ahb64 -o "$IVV" "$TB" "${DDRF[@]}" > "$OUT/compile_iv.log" 2>&1 \
    || { grep -E "error|Error" "$OUT/compile_iv.log" | head -8; echo "p10_ahb64: FAIL Icarus compile (log $OUT/compile_iv.log)"; exit 2; }
}
VLB="$OUT/vl/Vtb"
build_vl() {   # runs in the background, writes rc_vl_build.txt
  if [[ ${P10_AHB_REUSE:-0} == 1 && -x $VLB ]] && [[ -z $(find "$TB" "${DDRF[@]}" -newer "$VLB" 2>/dev/null) ]]; then echo 0 > "$OUT/rc_vl_build.txt"; echo "p10_ahb64: NOTE reusing $VLB"; return; fi
  ( verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-TIMESCALEMOD -Wno-INITIALDLY \
      -Wno-BLKANDNBLK -Wno-MULTIDRIVEN -Wno-UNOPTFLAT -Wno-PINMISSING --top-module tb_p10_ahb64 -Mdir "$OUT/vl" -o Vtb \
      "$TB" "${DDRF[@]}" > "$OUT/compile_vl.log" 2>&1; echo $? > "$OUT/rc_vl_build.txt" ) &
}
verdict() { grep -E "^TB_P10_AHB64: (PASS|FAIL)" "$1" | tail -1; }
checks_of() { sed -n 's/.*checks=\([0-9]*\).*/\1/p' <<< "$1"; }

# run one variant: <sim> <tag> <hper> <cper> <hph> <cph> <seed> <grp-hex> <nxfer> <extra plusargs...>
run_var() {
  local sim=$1 tag=$2 hper=$3 cper=$4 hph=$5 cph=$6 seed=$7 grp=$8 nx=$9; shift 9
  local log="$OUT/${tag}_${sim}.log"
  local args=( +HPER=$hper +CPER=$cper +HPH=$hph +CPH=$cph +SEED=$seed +GRP=$grp +SCALE=$SCALE +NXFER=$nx +A6US=$A6US "$@" )
  if [[ $sim == verilator ]]; then ( cd "$OUT" && "$VLB" "${args[@]}" > "$log" 2>&1; echo $? > "$OUT/rc_${tag}_${sim}.txt" )
  else ( cd "$OUT" && vvp -n "$IVV" "${args[@]}" > "$log" 2>&1; echo $? > "$OUT/rc_${tag}_${sim}.txt" ); fi
}
report_var() {  # <sim> <tag> <description>  -> prints one line, returns 0 on PASS
  local sim=$1 tag=$2 desc=$3
  local log="$OUT/${tag}_${sim}.log"
  local rc=$(cat "$OUT/rc_${tag}_${sim}.txt" 2>/dev/null || echo 99)
  local line=$(verdict "$log")
  echo "p10_ahb64[$tag $desc $sim]: rc=$rc ${line:-NO_VERDICT}" | tee -a "$OUT/summary.txt"
  [[ $rc == 0 && $line == "TB_P10_AHB64: PASS checks="* ]]
}

# ------------------------------------------------------------------ A8 injection tables
# id : name : groups (+GRP hex) : extra plusargs
MUT=(
 "1:hsize_forced_to_word:2:" "2:hwdata_lane_swap:1:" "3:haddr2_forced_0:1:" "4:haddr_bit14_flipped:1:" "5:hwrite_inverted_1_in_7:1:"
 "6:hresetn_pulses_lost:10:" "7:hresetn_glitch:1:" "8:busy_treated_as_transfer:1:" "9:hsel_ignored:1:" "10:hrdata_lane_swap:1:"
 "11:hresp_never_error:2:" "12:hrdata_bit_flip_at_phase_5:1:+DRIFT_H=30 +DRIFT_EVERY=40" "13:hready_stuck_low:1:" "14:one_cycle_error:2:"
 "15:wait_state_when_idle:1:" "16:mask_polarity_inverted:1:" "17:cmd_code_swapped:1:" "18:mi_addr_shifted:1:" "19:read_beat_dropped:1:"
 "20:read_beat_duplicated:1:" "21:read_data_without_command:1:" "22:cmd_ready_low_forever:1:" "23:rd_data_bit_flip:1:" "24:wr_data_bit_flip:1:"
 "25:mask_shifted_one_byte:1:" "26:rst_n_pulses_lost:10:" "27:rst_n_glitch:1:" "28:hwdata_one_cycle_late:1:" "29:mi_addr_beat_bit_flip:1:"
 "30:hready_X_when_idle:1:" "31:hrdata_upper_word_zero:1:" "32:cmd_changes_while_stalled:1:" "33:wdata_changes_while_stalled:1:"
 "34:native_command_duplicated:1:" "35:wdata_bit_flip_at_phase_5:1:+DRIFT_H=30 +DRIFT_EVERY=40" "36:stale_write_replay_after_rst_n:10:"
 "37:stale_read_data_after_hresetn:10:" "38:stale_write_replay_after_hresetn:10:" "39:error_second_cycle_hresp_okay:2:"
 "40:hrdata_X_on_read_completion:1:" "41:master_changes_address_while_waiting:1:" "42:master_changes_hwdata_while_waiting:1:"
 "43:word_read_other_lane_duplicated:1:" "44:ddr_memory_bit_flip:1:" "45:wr_data_end_X_when_idle:1:" "46:cmd_code_011_sometimes:1:"
 "47:mi_addr_misaligned_sometimes:1:" "48:mi_burst_low:1:" "49:wr_data_end_low:1:" "50:extra_write_data_beat:1:"
 "51:write_transfer_hidden_from_dut:1:" "52:status_X:1:" "53:haddr_bit31_into_bit30:1:" "54:transfer_after_error_hidden_from_dut:2:"
 "55:spurious_timeout_after_300_cycles:4:" "56:error_response_60_cycles_late:4:" "57:stale_read_data_after_timeout:4:"
 "58:okay_response_120_cycles_late:20:" "59:vfb_read_beat_duplicated:20:" "60:dma_never_started:20:" "61:cpu_reads_starved:20:" )
# extra (injection, group) pairs of the matrix mode: the same shims seen by the other groups
MATX=( "11:hresp_never_error:4:" "22:cmd_ready_low_forever:4:" "26:rst_n_pulses_lost:4:" "34:native_command_duplicated:4:" "13:hready_stuck_low:4:"
       "19:read_beat_dropped:4:" "1:hsize_forced_to_word:1:" "20:read_beat_duplicated:10:" "21:read_data_without_command:10:" "17:cmd_code_swapped:10:"
       "16:mask_polarity_inverted:10:" "2:hwdata_lane_swap:2:" "3:haddr2_forced_0:2:" "26:rst_n_pulses_lost_ddr_reset_access:10:+A5ONE +A5DDRERR"
       "13:hready_stuck_low_volume:40:+NXFER=3000" )

# ------------------------------------------------------------------ A8 mutants
if [[ $MODE == mutants ]]; then
  build_iv
  : > "$OUT/summary.txt"; fails=0; det=0; n=0
  ( cd "$OUT" && vvp -n "$IVV" +INJ=0 +GRP=3 +SCALE=4 +STOPFAIL > "$OUT/mut_0.log" 2>&1; echo $? > "$OUT/rc_mut_0.txt" )
  l0=$(verdict "$OUT/mut_0.log")
  if [[ $(cat "$OUT/rc_mut_0.txt") == 0 && $l0 == *PASS* ]]; then echo "mutant 0 (no injection): PASS as required: $l0" | tee -a "$OUT/summary.txt"
  else echo "mutant 0 (no injection): UNEXPECTED $l0" | tee -a "$OUT/summary.txt"; fails=$((fails+1)); fi
  i=0
  for m in "${MUT[@]}"; do
    f=("${(@s/:/)m}"); id=$f[1]; name=$f[2]; grp=$f[3]; extra=$f[4]
    ( cd "$OUT" && vvp -n "$IVV" +INJ=$id +GRP=$grp +SCALE=4 +A6US=60 +MAXMS=25 +STOPFAIL ${=extra} > "$OUT/mut_$id.log" 2>&1; echo $? > "$OUT/rc_mut_$id.txt" ) &
    i=$((i+1)); (( i % 2 == 0 )) && wait
  done
  wait
  for m in "${MUT[@]}"; do
    f=("${(@s/:/)m}"); id=$f[1]; name=$f[2]; grp=$f[3]
    rc=$(cat "$OUT/rc_mut_$id.txt" 2>/dev/null || echo 99); line=$(verdict "$OUT/mut_$id.log"); n=$((n+1))
    if [[ $rc != 0 && $line == *FAIL* ]]; then det=$((det+1)); echo "mutant $id ($name, groups $grp): detected by ${line##*first=}" | tee -a "$OUT/summary.txt"
    else fails=$((fails+1)); echo "mutant $id ($name, groups $grp): SURVIVED rc=$rc ${line:-NO_VERDICT}" | tee -a "$OUT/summary.txt"; fi
  done
  if (( fails == 0 )); then echo "p10_ahb64_mutants: PASS (baseline passes, $det/$n injections detected; logs in $OUT)"; exit 0; fi
  echo "p10_ahb64_mutants: FAIL ($fails problem(s); logs in $OUT)"; exit 1
fi

# ------------------------------------------------------------------ A8 matrix
if [[ $MODE == matrix ]]; then
  build_iv
  : > "$OUT/summary.txt"
  ( cd "$OUT" && vvp -n "$IVV" +INJ=0 +GRP=7F +SCALE=4 +NXFER=3000 +A6US=60 +MAXMS=40 > "$OUT/mat_base.log" 2>&1; echo $? > "$OUT/rc_mat_base.txt" )
  echo "matrix baseline: $(verdict "$OUT/mat_base.log")" | tee -a "$OUT/summary.txt"
  i=0
  for m in "${MUT[@]}" "${MATX[@]}"; do
    f=("${(@s/:/)m}"); id=$f[1]; grp=$f[3]; extra=$f[4]
    i=$((i+1)); tagm=$(printf "%03d" $i)
    echo "inj=$id groups=$grp extra=$extra" > "$OUT/mat_${tagm}.cmd"
    ( cd "$OUT" && vvp -n "$IVV" +INJ=$id +GRP=$grp +SCALE=4 +A6US=60 +MAXMS=25 ${=extra} > "$OUT/mat_${tagm}.log" 2>&1; echo $? > "$OUT/rc_mat_${tagm}.txt" ) &
    (( i % 2 == 0 )) && wait
  done
  wait
  python3 -B -I - "$OUT" <<'PY' | tee -a "$OUT/summary.txt"
import sys, re, glob, os
out = sys.argv[1]
def checks(fn):
    d = {}
    for l in open(fn, errors="replace"):
        m = re.match(r"TB_P10_AHB64: CHECK (\S+) pass=(\d+) fail=(\d+)", l)
        if m:
            d[m.group(1)] = (int(m.group(2)), int(m.group(3)))
    return d
base = checks(os.path.join(out, "mat_base.log"))
base_ok = sorted(k for k, (p, f) in base.items() if p > 0 and f == 0)
tripped = {}
rows = []
for fn in sorted(glob.glob(os.path.join(out, "mat_[0-9][0-9][0-9].log"))):
    side = open(fn[:-4] + ".cmd").read().strip()
    m = re.match(r"inj=(\d+) groups=(\S+) extra=(.*)", side)
    inj, grp, extra = int(m.group(1)), m.group(2), m.group(3)
    d = checks(fn)
    fails = sorted(k for k, (p, f) in d.items() if f > 0)
    for k in fails:
        tripped.setdefault(k, set()).add("%d/%s" % (inj, grp))
    rows.append((inj, grp + ((" " + extra) if extra else ""), fails))
for inj, grp, fails in rows:
    print("matrix INJ %d groups %s: %s" % (inj, grp, ", ".join(fails) if fails else "NOT DETECTED"))
never = [k for k in base_ok if k not in tripped]
print("matrix: %d checks pass in the baseline, %d of them were tripped by at least one injection" % (len(base_ok), len(base_ok) - len(never)))
print("matrix: never tripped (explanation in the TB header / report): %s" % (", ".join(never) if never else "none"))
undetected = [(i, g) for i, g, f in rows if not f]
sys.exit(1 if undetected else 0)
PY
  rcp=${pipestatus[1]}
  if (( rcp == 0 )); then echo "p10_ahb64_matrix: PASS (every injection tripped at least one check; logs in $OUT)"; exit 0; fi
  echo "p10_ahb64_matrix: FAIL (an injection was not detected; logs in $OUT)"; exit 1
fi

# ------------------------------------------------------------------ variants
# tag : hper ps : cper ps : hclk phase ps : clk phase ps : seed : extra plusargs
VARS=(
 "V1_20.0_10.0_ph0:20000:10000:0:0:1:"
 "V2_20.0_10.0_ph2.5:20000:10000:0:2500:2:"
 "V3_20.0_10.0_ph5.0:20000:10000:0:5000:3:"
 "V4_20.0_10.0_ph7.5:20000:10000:0:7500:4:"
 "V5_21.7_9.3:21700:9300:1234:0:5:"
 "V6_20.0_13.7:20000:13700:0:777:6:"
 "V7_18.3_10.0:18300:10000:0:0:7:"
 "V8_7.7_10.0_hclk_faster:7700:10000:0:3000:8:"
 "V9_drift_hclk:20000:10000:0:0:9:+DRIFT_H=20 +DRIFT_EVERY=40"
 "V10_drift_both:19000:10000:0:0:10:+DRIFT_H=17 +DRIFT_C=9 +DRIFT_EVERY=57" )
GRPALL=7F
ALLVARS=( "${VARS[@]}" )   # full variant list: XS below must not index the quick-reduced VARS (unset VARS[5] aborted --quick)
if [[ $MODE == quick ]]; then VARS=( "${VARS[1]}" "${VARS[5]}" "${VARS[8]}" ); GRPALL=3F; fi

if [[ $MODE == volume ]]; then
  [[ $SIM == verilator ]] || { echo "p10_ahb64: BLOCKED: --volume needs Verilator (1M transfers)"; exit 4; }
  build_vl; wait; [[ $(cat "$OUT/rc_vl_build.txt" 2>/dev/null || echo 1) == 0 ]] || { grep -E "%Error" "$OUT/compile_vl.log" | head -8; echo "p10_ahb64: FAIL Verilator build (log $OUT/compile_vl.log)"; exit 2; }
  : > "$OUT/summary.txt"
  # 21.7/9.3 = 7/3 exactly: a fixed pair of that ratio visits only three relative phases, so it runs with a slow drift of both periods
  VOL=( "VOL_drift_hclk:20000:10000:0:0:21:+DRIFT_H=20 +DRIFT_EVERY=40" "VOL_21.7_9.3_drift_both:21700:9300:0:0:22:+DRIFT_H=7 +DRIFT_C=3 +DRIFT_EVERY=63"
        "VOL_20.0_13.7:20000:13700:0:333:23:" "VOL_18.3_10.0_drift_both:18300:10000:0:0:24:+DRIFT_H=11 +DRIFT_C=7 +DRIFT_EVERY=61" )
  i=0
  for v in "${VOL[@]}"; do
    f=("${(@s/:/)v}"); run_var verilator $f[1] $f[2] $f[3] $f[4] $f[5] $f[6] 40 250000 ${=f[7]} &
    i=$((i+1)); (( i % 2 == 0 )) && wait
  done
  wait
  rc_all=0; tot=0; xf=0
  for v in "${VOL[@]}"; do
    f=("${(@s/:/)v}"); report_var verilator $f[1] "hper=$f[2] cper=$f[3]" || rc_all=1
    c=$(checks_of "$(verdict "$OUT/$f[1]_verilator.log")"); tot=$((tot + ${c:-0}))
    x=$(sed -n 's/.*xfers=\([0-9]*\).*/\1/p' "$OUT/$f[1]_verilator.log" | tail -1); xf=$((xf + ${x:-0}))
    grep -E "phase_bins_hit|read_mismatch_by_phase" "$OUT/$f[1]_verilator.log" | sed "s/^/   [$f[1]] /"
  done
  if (( rc_all == 0 )); then echo "p10_ahb64_volume: PASS (AHB transfers=$xf, checks=$tot; logs in $OUT)"; exit 0; fi
  echo "p10_ahb64_volume: FAIL (see the logs in $OUT)"; exit 1
fi

# ---- standard / quick
if [[ $REPORT_ONLY != 1 ]]; then
  if [[ $SIM == verilator ]]; then build_vl; fi
  build_iv
  : > "$OUT/summary.txt"
fi
rc_all=0
XS=( "${ALLVARS[1]}" "${ALLVARS[5]}" )
if [[ $SIM == iverilog ]]; then
  if [[ $REPORT_ONLY != 1 ]]; then
    i=0
    for v in "${VARS[@]}"; do
      f=("${(@s/:/)v}"); run_var iverilog $f[1] $f[2] $f[3] $f[4] $f[5] $f[6] $GRPALL $NXFER ${=f[7]} &
      i=$((i+1)); (( i % 2 == 0 )) && wait
    done
    wait
  fi
  for v in "${VARS[@]}"; do f=("${(@s/:/)v}"); report_var iverilog $f[1] "hper=$f[2] cper=$f[3]" || rc_all=1; done
else
  if [[ $REPORT_ONLY != 1 ]]; then
    # Icarus short cross-check runs while Verilator builds (two processes at most: the build and one Icarus run at a time)
    for v in "${XS[@]}"; do
      f=("${(@s/:/)v}")
      ( cd "$OUT" && vvp -n "$IVV" +HPER=$f[2] +CPER=$f[3] +HPH=$f[4] +CPH=$f[5] +SEED=$f[6] +GRP=1F +SCALE=5 +NXFER=0 +A6US=60 ${=f[7]} > "$OUT/X_$f[1]_iverilog.log" 2>&1; echo $? > "$OUT/rc_X_$f[1]_iverilog.txt" )
    done
    wait
    [[ $(cat "$OUT/rc_vl_build.txt" 2>/dev/null || echo 1) == 0 ]] || { grep -E "%Error" "$OUT/compile_vl.log" | head -8; echo "p10_ahb64: FAIL Verilator build (log $OUT/compile_vl.log)"; exit 2; }
    for v in "${XS[@]}"; do   # the same plusargs under Verilator: identical verdict line expected
      f=("${(@s/:/)v}")
      ( cd "$OUT" && "$VLB" +HPER=$f[2] +CPER=$f[3] +HPH=$f[4] +CPH=$f[5] +SEED=$f[6] +GRP=1F +SCALE=5 +NXFER=0 +A6US=60 ${=f[7]} > "$OUT/X_$f[1]_verilator.log" 2>&1; echo $? > "$OUT/rc_X_$f[1]_verilator.txt" )
    done
    i=0
    for v in "${VARS[@]}"; do
      f=("${(@s/:/)v}"); run_var verilator $f[1] $f[2] $f[3] $f[4] $f[5] $f[6] $GRPALL $NXFER ${=f[7]} &
      i=$((i+1)); (( i % 2 == 0 )) && wait
    done
    wait
  fi
  for v in "${XS[@]}"; do
    f=("${(@s/:/)v}")
    li=$(verdict "$OUT/X_$f[1]_iverilog.log"); lv=$(verdict "$OUT/X_$f[1]_verilator.log")
    ri=$(cat "$OUT/rc_X_$f[1]_iverilog.txt" 2>/dev/null || echo 99); rv=$(cat "$OUT/rc_X_$f[1]_verilator.txt" 2>/dev/null || echo 99)
    echo "p10_ahb64[X $f[1] short]: icarus rc=$ri ${li:-NO_VERDICT} | verilator rc=$rv ${lv:-NO_VERDICT}" | tee -a "$OUT/summary.txt"
    if [[ $ri != 0 || $rv != 0 || $li != "TB_P10_AHB64: PASS checks="* || $li != $lv ]]; then echo "p10_ahb64: FAIL the simulators disagree or fail on the short run"; rc_all=1; fi
  done
  for v in "${VARS[@]}"; do f=("${(@s/:/)v}"); report_var verilator $f[1] "hper=$f[2] cper=$f[3]" || rc_all=1; done
fi
tot=0
for v in "${VARS[@]}"; do f=("${(@s/:/)v}"); c=$(checks_of "$(verdict "$OUT/$f[1]_${SIM}.log")"); tot=$((tot + ${c:-0})); done
xf=0
for v in "${VARS[@]}"; do f=("${(@s/:/)v}"); x=$(sed -n 's/.*xfers=\([0-9]*\).*/\1/p' "$OUT/$f[1]_${SIM}.log" | tail -1); xf=$((xf + ${x:-0})); done
# measurements per variant (latencies in hclk cycles)
echo "measurements (hclk cycles): idle = CPU only, default model latency 9..21; loaded = VFB display+camera streams and both DMA channels saturating (default model latency); worst = maximum over the four model latency settings" | tee -a "$OUT/summary.txt"
for v in "${VARS[@]}"; do
  f=("${(@s/:/)v}"); lg="$OUT/$f[1]_${SIM}.log"
  tr=$(sed -n 's/.*timeout read: ERROR starts \([0-9]*\) hclk.*/\1/p' "$lg" | head -1)
  ir=$(sed -n 's/.*group=A2 errors type=read n=[0-9]* \(min=[0-9]* mean=[0-9.]* max=[0-9]*\).*/\1/p' "$lg" | head -1)
  iw=$(sed -n 's/.*group=A2 errors type=write n=[0-9]* \(min=[0-9]* mean=[0-9.]* max=[0-9]*\).*/\1/p' "$lg" | head -1)
  ie=$(sed -n 's/.*group=A2 errors type=illegal_error n=[0-9]* \(min=[0-9]* mean=[0-9.]* max=[0-9]*\).*/\1/p' "$lg" | head -1)
  lr=$(sed -n 's/.*contention\[lat 9\.\.21\].*read \(min=[0-9]* mean=[0-9]* max=[0-9]*\), write \(min=[0-9]* mean=[0-9]* max=[0-9]*\).*/read \1, write \2/p' "$lg" | head -1)
  wc=$(sed -n 's/.*worst CPU latency read=\([0-9]*\) write=\([0-9]*\).*/read=\1 write=\2/p' "$lg" | head -1)
  echo "  [$f[1]] timeout ERROR starts at hclk cycle ${tr:-n/a}; idle read ${ir:-n/a}, write ${iw:-n/a}, illegal-access ERROR ${ie:-n/a}; loaded ${lr:-n/a}; worst under contention ${wc:-n/a}" | tee -a "$OUT/summary.txt"
done
if (( rc_all == 0 )); then echo "p10_ahb64: PASS (${#VARS} variants, simulator $SIM, AHB transfers=$xf, checks=$tot; logs in $OUT)"; exit 0; fi
echo "p10_ahb64: FAIL (see the logs in $OUT)"; exit 1
