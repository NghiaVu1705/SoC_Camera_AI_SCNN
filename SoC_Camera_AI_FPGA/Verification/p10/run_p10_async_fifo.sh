#!/bin/zsh
# Independent DV runner for eits_p10_async_fifo (Verification Plan VM-11, lane VA).
#
# usage: run_p10_async_fifo.sh <OUTDIR>
#        run_p10_async_fifo.sh --mutants <OUTDIR>      TB qualification: spec-model mutants must FAIL
#
# Normal run (all build products and logs go to <OUTDIR>, never into the package):
#   1  Icarus short run   +SCALE=2  (2 % of the word counts, all 9 environments)
#   2  Verilator build    (--binary --timing) of the same TB, run +SCALE=2: it must print the identical
#      verdict line and check count as the Icarus run (same TB, two simulators)
#   3  Verilator full run +SCALE=100: 10^6 words in the camera clock pair 129/100 MHz and 8 further
#      environments (84/100, 100/50, 50/100, 129/50, equal clocks coincident and 90 degrees apart,
#      100.00/100.02 and 129.00/128.97 MHz drifting phase, depths 4..512, widths 8..256)
#   Icarus is about 20x slower than Verilator on this TB; with FIFO_SIM=iverilog the full run uses Icarus.
#   Steps 1 and the Verilator build run concurrently, steps 2 and 3 run concurrently (2 processes at most).
#
# env:  EITS_FPGA_ROOT  package SoC_Camera_AI_FPGA (default: two levels above this file)
#       FIFO_SIM        verilator (default) | iverilog      simulator of the full run
#       FIFO_SCALE      percent of the word counts of the full run (default 100)
#       FIFO_GRAY       1 (default) adds the white-box check that the DUT's Gray pointers (wgray/rgray) move one bit
#                       per step; 0 disables it (needed only if the RTL renames those registers)
# Last line = verdict.  Exit 0 PASS, 1 FAIL, 2 build problem, 4 BLOCKED (tool missing).
set -u
HERE=${0:A:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
RTL="$ROOT/src/rtl_p10"
SELFTEST=0
if [[ ${1:-} == --mutants ]]; then SELFTEST=1; shift; fi
(( $# >= 1 )) || { print -u2 "usage: $0 [--mutants] <OUTDIR>"; exit 64; }
mkdir -p "$1" || { echo "p10_async_fifo: FAIL cannot create $1"; exit 2; }
OUT=${1:A}
PKG=${ROOT:h:A}
case "$OUT" in "$PKG"|"$PKG"/*) echo "p10_async_fifo: FAIL refusing to write inside the package: $OUT"; exit 2 ;; esac
for t in iverilog vvp; do
  (( $+commands[$t] )) || { echo "p10_async_fifo: BLOCKED: $t not found in PATH"; exit 4; }
done
[[ -r $RTL/eits_p10_async_fifo.v ]] || { echo "p10_async_fifo: BLOCKED: $RTL/eits_p10_async_fifo.v missing"; exit 4; }
TB="$HERE/tb_p10_async_fifo.v"
DUT="$RTL/eits_p10_async_fifo.v"
rm -f "$OUT"/rc_*.txt(N) "$OUT"/run_*.log(N) "$OUT"/short_diff.txt(N)     # no verdict of an earlier run may be mistaken for this one
GRAY=()
[[ ${FIFO_GRAY:-1} == 1 ]] && GRAY=(-DP10_FIFO_GRAY)
SCALE=${FIFO_SCALE:-100}

# ------------------------------------------------------------------ mutant self-test
if (( SELFTEST )); then
  # spec-model FIFO with an injected bug (BUG 0 = correct model); three environments, small word counts
  names=(correct "capacity one short" "write accepted when full" "read advances when empty" "data corrupt at wrap" \
         "rd_data changes while stalled" "read pointer not reset" "wr_ready stuck after 1000 writes" "rd_data one cycle late")
  fails=0; killed=0
  for b in 0 1 2 3 4 5 6 7 8; do
    iverilog -g2012 -Wno-timescale -s tb_p10_async_fifo -DP10_FIFO_MUT=$b -o "$OUT/mut$b.vvp" "$TB" > "$OUT/mut$b.compile.log" 2>&1 \
      || { tail -5 "$OUT/mut$b.compile.log"; echo "p10_async_fifo: FAIL compile of mutant $b"; exit 2; }
    ( cd "$OUT" && vvp -n "mut$b.vvp" +SCALE=1 +ENVS=A1 +STOPFAIL > "$OUT/mut$b.run.log" 2>&1 ); rc=$?
    line=$(grep -E "^TB_P10_ASYNC_FIFO: (PASS|FAIL)" "$OUT/mut$b.run.log" | tail -1)
    first=$(grep -m1 "MISMATCH" "$OUT/mut$b.run.log" | sed 's/^TB_P10_ASYNC_FIFO: MISMATCH //' | cut -c1-110)
    if (( b == 0 )); then
      if [[ $rc == 0 && $line == *PASS* ]]; then echo "mutant $b (${names[$((b+1))]}): PASS as required: $line"; else echo "mutant $b (${names[$((b+1))]}): UNEXPECTED $line"; fails=$((fails+1)); fi
    else
      if [[ $rc != 0 && $line == *FAIL* ]]; then echo "mutant $b (${names[$((b+1))]}): killed: $first"; killed=$((killed+1)); else echo "mutant $b (${names[$((b+1))]}): SURVIVED: $line"; fails=$((fails+1)); fi
    fi
  done
  # mutants of the real RTL text (the pattern must exist; a missing pattern is a SKIP, never a pass)
  python3 -B - "$DUT" "$OUT" > "$OUT/rtl_mutants.txt" <<'PYM'
import sys, os
src = open(sys.argv[1]).read()
out = sys.argv[2]
M = [
 ("R1", "full compare without the inverted MSBs (full == empty)", "wire full  = (wgray == {~wgray_s2[AW:AW-1], wgray_s2[AW-2:0]});", "wire full  = (wgray == {wgray_s2[AW:AW-1], wgray_s2[AW-2:0]});"),
 ("R2", "wr_ready always high (no write back-pressure)", "assign wr_ready = !full;", "assign wr_ready = 1'b1;"),
 ("R3", "rd_valid always high (no empty flag)", "assign rd_valid = !empty;", "assign rd_valid = 1'b1;"),
 ("R4", "write data corrupted at the stored word", "mem[wbin[AW-1:0]] <= wr_data;", "mem[wbin[AW-1:0]] <= wr_data ^ {{(WIDTH-1){1'b0}}, 1'b1};"),
 ("R5", "read address uses the Gray pointer", "assign rd_data = mem[rbin[AW-1:0]];", "assign rd_data = mem[rgray[AW-1:0]];"),
 ("R6", "read pointer not reset", "rbin  <= {(AW+1){1'b0}};", "rbin  <= rbin;"),
 ("R7", "write pointer crosses as binary (not Gray)", "wgray <= bin2gray(wbin + 1'b1);", "wgray <= wbin + 1'b1;"),
 ("R8", "memory written when full (ignores wr_ready)", "wire do_wr = wr_valid && wr_ready;", "wire do_wr = wr_valid;"),
 ("R9", "read pointer advances on rd_ready alone", "wire do_rd = rd_valid && rd_ready;", "wire do_rd = rd_ready;"),
]
for mid, desc, old, new in M:
    p = src.find(old)
    if p < 0:
        print("%s|SKIP|%s (pattern not found: the RTL changed)" % (mid, desc))
        continue
    open(os.path.join(out, mid + ".v"), "w").write(src[:p] + new + src[p + len(old):])
    print("%s|RUN|%s" % (mid, desc))
PYM
  rtl_bad=0; rtl_killed=0; rtl_run=0
  while IFS='|' read -r mid st desc; do
    if [[ $st == SKIP ]]; then echo "RTL mutant $mid: SKIPPED $desc"; continue; fi
    rtl_run=$((rtl_run+1))
    iverilog -g2012 -Wno-timescale -s tb_p10_async_fifo $GRAY -o "$OUT/$mid.vvp" "$TB" "$OUT/$mid.v" > "$OUT/$mid.compile.log" 2>&1 \
      || { tail -5 "$OUT/$mid.compile.log"; echo "p10_async_fifo_mutants: FAIL compile of RTL mutant $mid"; exit 2; }
    ( cd "$OUT" && vvp -n "$mid.vvp" +SCALE=1 +ENVS=A1 +STOPFAIL > "$OUT/$mid.run.log" 2>&1 ); rc=$?
    line=$(grep -E "^TB_P10_ASYNC_FIFO: (PASS|FAIL)" "$OUT/$mid.run.log" | tail -1)
    first=$(grep -m1 "MISMATCH" "$OUT/$mid.run.log" | sed 's/^TB_P10_ASYNC_FIFO: MISMATCH //' | cut -c1-110)
    if [[ $rc != 0 && $line == *FAIL* ]]; then echo "RTL mutant $mid ($desc): killed: $first"; rtl_killed=$((rtl_killed+1)); else echo "RTL mutant $mid ($desc): SURVIVED: $line"; rtl_bad=$((rtl_bad+1)); fi
  done < "$OUT/rtl_mutants.txt"
  fails=$((fails + rtl_bad))
  if (( fails == 0 )); then echo "p10_async_fifo_mutants: PASS (spec model passes, $killed/8 spec-model mutants killed, $rtl_killed/$rtl_run RTL-text mutants killed; logs in $OUT)"; exit 0; fi
  echo "p10_async_fifo_mutants: FAIL ($fails problem(s); logs in $OUT)"; exit 1
fi

# ------------------------------------------------------------------ build
HAVE_VL=0; (( $+commands[verilator] )) && HAVE_VL=1
SIM=${FIFO_SIM:-verilator}
if [[ $SIM == verilator && $HAVE_VL == 0 ]]; then
  echo "p10_async_fifo: NOTE verilator not found, the full run uses Icarus (slow)"; SIM=iverilog
fi

iverilog -g2012 -Wall -Wno-timescale -s tb_p10_async_fifo $GRAY -o "$OUT/tb_iv.vvp" "$TB" "$DUT" > "$OUT/compile_iv.log" 2>&1 \
  || { tail -8 "$OUT/compile_iv.log"; echo "p10_async_fifo: FAIL Icarus compile (log $OUT/compile_iv.log; FIFO_GRAY=0 drops the Gray probe)"; exit 2; }

if [[ $SIM == verilator ]]; then
  ( verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-CASEINCOMPLETE $GRAY \
      --top-module tb_p10_async_fifo -Mdir "$OUT/vl" -o Vfifo "$TB" "$DUT" > "$OUT/compile_vl.log" 2>&1; echo $? > "$OUT/rc_vl_build.txt" ) &
fi
# Icarus short run while Verilator builds
( cd "$OUT" && vvp -n tb_iv.vvp +SCALE=2 > "$OUT/run_iv_short.log" 2>&1; echo $? > "$OUT/rc_iv_short.txt" ) &
wait

verdict() {   # <log> -> prints the TB verdict line
  grep -E "^TB_P10_ASYNC_FIFO: (PASS|FAIL)" "$1" | tail -1
}
rc_all=0
if [[ $SIM == verilator ]]; then
  [[ $(cat "$OUT/rc_vl_build.txt" 2>/dev/null || echo 1) == 0 ]] \
    || { tail -8 "$OUT/compile_vl.log"; echo "p10_async_fifo: FAIL Verilator build (log $OUT/compile_vl.log)"; exit 2; }
fi

# ------------------------------------------------------------------ run
if [[ $SIM == verilator ]]; then
  ( cd "$OUT" && ./vl/Vfifo +SCALE=2 > "$OUT/run_vl_short.log" 2>&1; echo $? > "$OUT/rc_vl_short.txt" ) &
  ( cd "$OUT" && ./vl/Vfifo +SCALE=$SCALE > "$OUT/run_full.log" 2>&1; echo $? > "$OUT/rc_full.txt" ) &
else
  ( cd "$OUT" && vvp -n tb_iv.vvp +SCALE=$SCALE > "$OUT/run_full.log" 2>&1; echo $? > "$OUT/rc_full.txt" ) &
fi
wait

l_iv=$(verdict "$OUT/run_iv_short.log"); r_iv=$(cat "$OUT/rc_iv_short.txt" 2>/dev/null || echo 99)
echo "p10_async_fifo[icarus short]:   rc=$r_iv ${l_iv:-NO_VERDICT}"
[[ $r_iv == 0 && $l_iv == "TB_P10_ASYNC_FIFO: PASS checks="* ]] || rc_all=1
if [[ $SIM == verilator ]]; then
  l_vs=$(verdict "$OUT/run_vl_short.log"); r_vs=$(cat "$OUT/rc_vl_short.txt" 2>/dev/null || echo 99)
  echo "p10_async_fifo[verilator short]: rc=$r_vs ${l_vs:-NO_VERDICT}"
  [[ $r_vs == 0 && $l_vs == "TB_P10_ASYNC_FIFO: PASS checks="* ]] || rc_all=1
  if [[ $l_iv != $l_vs ]]; then echo "p10_async_fifo: FAIL the two simulators disagree on the short run ('$l_iv' vs '$l_vs')"; rc_all=1; fi
  # per-environment counters of the short runs must agree as well
  if ! diff <(grep "INFO env" "$OUT/run_iv_short.log") <(grep "INFO env" "$OUT/run_vl_short.log") > "$OUT/short_diff.txt" 2>&1; then
    echo "p10_async_fifo: FAIL per-environment counters differ between Icarus and Verilator (see $OUT/short_diff.txt)"; rc_all=1
  fi
fi
l_full=$(verdict "$OUT/run_full.log"); r_full=$(cat "$OUT/rc_full.txt" 2>/dev/null || echo 99)
echo "p10_async_fifo[$SIM full, scale $SCALE]: rc=$r_full ${l_full:-NO_VERDICT}"
grep -E "^TB_P10_ASYNC_FIFO: (INFO|MISMATCH)" "$OUT/run_full.log" | cut -c1-200 | head -${FIFO_SHOW:-40}
[[ $r_full == 0 && $l_full == "TB_P10_ASYNC_FIFO: PASS checks="* ]] || rc_all=1
if (( rc_all == 0 )); then
  nw=$(grep -E "INFO env0 " "$OUT/run_full.log" | sed -n 's/.*words=\([0-9]*\).*/\1/p')
  echo "p10_async_fifo: PASS ${l_full#TB_P10_ASYNC_FIFO: PASS } (full run $SIM, camera-pair words=$nw; Icarus/Verilator short runs agree; logs in $OUT)"
  exit 0
fi
echo "p10_async_fifo: FAIL (see the logs in $OUT)"
exit 1
