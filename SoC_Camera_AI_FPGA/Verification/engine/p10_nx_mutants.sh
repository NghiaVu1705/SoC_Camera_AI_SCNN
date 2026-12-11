#!/bin/zsh
# p10_nx_mutants.sh - port-level mutation campaign that tests the INDEPENDENT testbench of eits_p10_node_exec itself (block NX).
#
# For a testbench "PASS" to mean something, the testbench has to be able to FAIL.  This script generates the wrapper
# p10_nx_mut_wrap (p10_nx_mut_gen.py: same ports as the DUT, the DUT inside, one perturbation selected by +MUT=<n> of what is seen
# at the ports: a field of a command / job / store op flipped, a pulse delayed / duplicated / suppressed, a handshake made late,
# X injected, ...), compiles the testbench against it and runs every mutant on the shortest scenario that exercises it.  A mutant is
# KILLED when the testbench reports FAIL; the control run (+MUT=0, transparent wrapper) must PASS.  The DUT RTL is not modified.
#
# usage: p10_nx_mutants.sh <MUTDIR>      (MUTDIR = <runner OUTDIR>/mutants: expects ../vec, ../gen/hex from run_node_exec_tb.sh)
# Last stdout line: NX-MUTANTS: <n> mutants, <k> killed, <s> survived [, control FAILED]
# Exit status: 0 all killed and control PASS, 1 survivors or control failure, 2 usage / missing inputs, 4 compile error.
set -u
HERE=${0:a:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
[[ $# -ge 1 ]] || { print -u2 "usage: $0 <MUTDIR>"; exit 2; }
OUT=${1:A}; mkdir -p $OUT
BASE=${OUT:h}
DUT_SRC=${DUT_SRC:-$ROOT/src/rtl_p10/eits_p10_node_exec.v}
[[ -r $BASE/vec/nx_layout.vh && -r $BASE/gen/hex/stage.hex256 ]] || { echo "missing $BASE/vec or $BASE/gen/hex (run run_node_exec_tb.sh first)"; exit 2; }

python3 -B $HERE/p10_nx_mut_gen.py --dut $DUT_SRC --out $OUT/p10_nx_mut_wrap.v || exit 2
FL=$OUT/mut.f
{ print -r -- $HERE/tb_p10_node_exec.v; for s in rl wl sl tw os par nc; do print -r -- $HERE/p10_nx_stub_$s.v; done
  print -r -- $OUT/p10_nx_mut_wrap.v; print -r -- $DUT_SRC; } > $FL
VVP=$OUT/tb_mut.vvp
iverilog -g2012 -Wall -Wno-timescale -I $BASE/vec -DNX_DUT=p10_nx_mut_wrap -s tb_p10_node_exec -o $VVP -f $FL > $OUT/compile.log 2>&1 || {
  echo "COMPILE ERROR (see $OUT/compile.log)"; head -10 $OUT/compile.log; echo "NX-MUTANTS: compile error"; exit 4; }

typeset -a SPEC
add() { SPEC+=("$1|$2|$3"); }
# ---- command stream: one bit of par_setup_command flipped (all 3,312 bits are compared: first / last bit of every field + samples)
for b in 0 63 64 95 96 300 607 608 614 615 616 871 872 1127 1128 1383 1384 1447 1448 1479 1480 1511 1512 1575 1576 1639 1640 1671 1672 1703 \
         1704 1713 1714 1723 1724 1739 1740 1746 1747 1762 1763 1764 1795 1827 1828 1859 1860 1861 1862 1893 1894 1895 1896 1898 1899 1930 \
         1931 1962 1963 1994 1995 2026 2027 2058 2059 2090 2091 2092 2093 2156 2157 2188 2189 2220 2221 2293 2309 2324 2325 2341 2357 2373 \
         2389 2405 2421 2437 2446 2448 2459 2460 2492 2524 2555 2556 2587 2700 2939 2940 2999 3227 3228 3270 3299 3300 3305 3311; do
  add "cmd bit $b" "+MUT=1 +MUTBIT=$b +MUTAT=3" smoke
done
add "cmd bit 1897 (ocr_edge8) of an OCR command" "+MUT=1 +MUTBIT=1897 +MUTAT=222" edge8
# ---- source-loader job fields
for s in 0 1 2 3 4 5 6 7 8 9 10 11 12; do add "sl job field $s" "+MUT=2 +MUTSUB=$s +MUTAT=2" smoke; done
# ---- tensor-writer job fields
for s in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do add "tw job field $s" "+MUT=3 +MUTSUB=$s +MUTAT=3" smoke; done
add "tw job head flag LAST (bit 0, head node 59)" "+MUT=3 +MUTSUB=21 +MUTAT=144" smoke
add "tw job head flag FIRST (bit 1, head node 59)" "+MUT=3 +MUTSUB=22 +MUTAT=144" smoke
add "tw head flags both inverted (all jobs)" "+MUT=52" smoke
# ---- store control fields (op index since reset: 0 BIND, 1 CLAIM0, 2 CLAIM1, 3 SEAL0, 4 RETIRE0, 5 RELEASE0)
add "os op code" "+MUT=4 +MUTSUB=0 +MUTAT=3" smoke
add "os target" "+MUT=4 +MUTSUB=1 +MUTAT=3" smoke
add "os claim descriptor bit 200" "+MUT=4 +MUTSUB=2 +MUTAT=1" smoke
add "os claim descriptor bit 3" "+MUT=4 +MUTSUB=9 +MUTAT=2" smoke
add "os descriptor tag (SEAL)" "+MUT=4 +MUTSUB=3 +MUTAT=3" smoke
add "os backend_done = 0 (RETIRE)" "+MUT=4 +MUTSUB=4 +MUTAT=4" smoke
add "os useful bytes (RETIRE)" "+MUT=4 +MUTSUB=5 +MUTAT=4" smoke
add "os bank lease" "+MUT=4 +MUTSUB=6 +MUTAT=5" smoke
add "os bank job" "+MUT=4 +MUTSUB=7 +MUTAT=5" smoke
add "os bank corr" "+MUT=4 +MUTSUB=8 +MUTAT=5" smoke
add "os RELEASE target" "+MUT=57 +MUTAT=5" smoke
# ---- weight-loader request fields (request 0 LOAD_ARM, 1 first PARAM_FETCH)
for s in 0 1 2 3 4; do add "wl request field $s (LOAD_ARM)" "+MUT=5 +MUTSUB=$s +MUTAT=0" smoke; done
add "wl request paddr (PARAM_FETCH)" "+MUT=5 +MUTSUB=5 +MUTAT=1" smoke
# ---- non-conv hand-off (helmet MEAN36), LIF / ADD specific fields on the coarse chain
for s in 0 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17; do add "nc hand-off field $s" "+MUT=6 +MUTSUB=$s +MUTAT=0" smoke; done
add "nc_frame_cfg (LIF)" "+MUT=6 +MUTSUB=18 +MUTAT=0" coarse13
add "nc_state_valid (LIF)" "+MUT=6 +MUTSUB=19 +MUTAT=0" coarse13
add "nc_src_b_base (ADD)" "+MUT=6 +MUTSUB=20 +MUTAT=1" coarse13
# ---- selectors / identity outputs held wrong
add "exec_sel inverted bit" "+MUT=7" smoke
add "wr_sel inverted bit" "+MUT=8" smoke
add "os_write_target inverted" "+MUT=9" smoke
add "par_plane_words + 1" "+MUT=10" smoke
add "nx_weight_lease bit" "+MUT=11" smoke
add "nx_ref_bundle bit" "+MUT=12" smoke
add "nx_ref_valid inverted" "+MUT=13" smoke
add "nx_ref_avail bit" "+MUT=14" smoke
add "par_proof_valid stuck 0" "+MUT=53" smoke
# ---- timing requirements (S3.3)
add "release_ready seen 3 cycles late (release_valid > 2)" "+MUT=20" timing
add "disp_ready 5 cycles late" "+MUT=21" smoke
add "SEAL valid 5 cycles late" "+MUT=22" timing
add "writer job valid 5 cycles late" "+MUT=23" timing
add "node_done 50 cycles late" "+MUT=24" timing
add "parent idle seen 5 cycles late (setup)" "+MUT=25" timing
add "perf_cycles + 9" "+MUT=26" smoke
add "perf_valid duplicated" "+MUT=27" smoke
add "perf_node wrong" "+MUT=58" smoke
add "wload echo suppressed" "+MUT=28" smoke
add "wload echo one cycle late" "+MUT=29" smoke
# ---- protocol violations
add "setup_valid held 2 cycles" "+MUT=30" smoke
add "release_valid held 2 cycles" "+MUT=31" smoke
add "spurious node_done" "+MUT=32" smoke
add "output_retired stuck 1" "+MUT=33" smoke
add "output_retired stuck 0" "+MUT=34" smoke
add "synthetic engine_progress pulses" "+MUT=35" smoke
add "child progress not forwarded" "+MUT=36" smoke
add "nx_guard_any stuck 0" "+MUT=37" faultmini
add "nx_guard_any stuck 1" "+MUT=38" smoke
add "node_fault code corrupted" "+MUT=39" faultmini
add "node_fault suppressed" "+MUT=40" faultmini
add "node_fault 10 cycles late" "+MUT=41" faultmini
add "rl_req_layer != 0" "+MUT=42" smoke
add "rl_bundle_ready always 1" "+MUT=43" smoke
add "sl_req_valid dropped while waiting" "+MUT=44" stress
add "os payload changed while waiting" "+MUT=45" stress
add "disp_ready a pulse instead of a level" "+MUT=47" smoke
add "X on os_ctl_valid" "+MUT=49" smoke
add "spurious sl_pool_free pulse during a command" "+MUT=50" smoke
add "extra record request (two outstanding)" "+MUT=51" smoke
add "nx_idle stuck 1" "+MUT=55" smoke
add "nx_idle stuck 0" "+MUT=56" smoke

BASEPA=(+VECDIR=$BASE/vec +HEXDIR=$BASE/gen/hex +MAXCYC=1500000 +SEED=1)
runspec() {   # runspec <index> <spec>  -> writes $OUT/m_<index>.res
  local idx=$1 spec=$2
  local name=${spec%%|*} rest=${spec#*|}
  local pa=${rest%%|*} sc=${rest#*|}
  local -a args; args=($BASEPA)
  local s; for s in ${(s:,:)sc}; do args+=(+SCEN_$s); done
  args+=(${=pa})
  vvp -n $VVP $args > $OUT/m_$idx.log 2>&1
  local rc=$?
  local v=$(grep -E '^TB_P10_NODE_EXEC: (PASS|FAIL)' $OUT/m_$idx.log | tail -1)
  local first=$(grep -E '^TB: (ERROR|HANG)' $OUT/m_$idx.log | head -1 | cut -c1-150)
  if [[ $v == *FAIL* || $rc -ne 0 ]]; then print -r -- "KILLED|$name|$first" > $OUT/m_$idx.res
  else print -r -- "SURVIVED|$name|$v" > $OUT/m_$idx.res; fi
}
# control run: transparent wrapper must PASS
runspec 0 "control (+MUT=0, transparent wrapper)|+MUT=0|smoke"
ctl=$(cut -d'|' -f1 $OUT/m_0.res)
if [[ $ctl != SURVIVED ]]; then echo "MUT control run FAILED (transparent wrapper): $(cat $OUT/m_0.res)"; echo "NX-MUTANTS: control FAILED"; exit 1; fi
echo "MUT control (transparent wrapper) PASS"
n=${#SPEC}; i=1
while (( i <= n )); do
  runspec $i "${SPEC[$i]}" &
  (( i + 1 <= n )) && runspec $((i+1)) "${SPEC[$((i+1))]}" &
  wait
  (( i += 2 ))
done
killed=0; surv=0
for (( i = 1; i <= n; i++ )); do
  r=$(cat $OUT/m_$i.res)
  st=${r%%|*}; rest=${r#*|}
  if [[ $st == KILLED ]]; then (( killed++ )); print -r -- "MUT $i ${rest%%|*}: KILLED (${rest#*|})"
  else (( surv++ )); print -r -- "MUT $i ${rest%%|*}: SURVIVED (${rest#*|})"; fi
done
echo "NX-MUTANTS: $n mutants, $killed killed, $surv survived"
(( surv == 0 )) && exit 0 || exit 1
