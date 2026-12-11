#!/bin/zsh
# run_tensor_writer_tb.sh - run the INDEPENDENT testbenches of eits_p10_tensor_writer and eits_p10_head_writer
# (block TW, VM-17 / VM-13, work package WP3): tb_p10_tensor_writer.v around the REAL canonical eits_output_store on the
# vendor BSRAM model, and tb_p10_head_writer.v (standalone head writer), both with the own engine-master DDR model
# p10_tw_ddr_model.v and the independent Python reference Verification/oracle/p10_tw_ref.py.
#
# The runner regenerates the vectors with the package tools into <OUTDIR> (the program bundle with gen_p10_program.py,
# golden tensors through golden_io.py), runs the reference self checks (the reference must reproduce the package generator
# and the golden tensors before it is used), builds the testbenches with iverilog (-g2012 -Wall -Wno-timescale, file lists
# written below) and, for the long suites, with Verilator (--binary --timing; the campaign rule: short cases give the same
# result on both simulators), runs every suite and post-checks the dumped ring records in Python (firmware-style
# reassembly == golden).  Nothing is written into the package.
#
# usage: run_tensor_writer_tb.sh [options] <OUTDIR outside the package>
#   --quick              short regression (smaller sets, fewer profiles)
#   --sim LIST           comma list of simulators: iverilog, verilator (default: iverilog,verilator)
#   --jobs N             simulations in parallel (default 2)
#   --case CASE          golden sample (default case00); --also-case01 additionally runs the real sets for case01
#   --reference          run the testbenches against the contract-derived reference DUTs (control run, no PERF)
#   --mutants            run the mutation test of the testbenches (reference DUTs, +MUT=n; every planted bug must fail)
#   --dut-tw FILES       DUT sources of the tensor writer (default: eits_p10_tensor_writer.v + eits_p10_head_writer.v)
#   --dut-tw-module M    DUT module name (default eits_p10_tensor_writer)
#   --dut-hw FILE        head writer source for the standalone testbench (default eits_p10_head_writer.v)
#   --dut-hw-module M    default eits_p10_head_writer
#   --no-gen             reuse the vectors of a previous run in <OUTDIR>
# Last stdout line = the verdict 'TB_P10_TENSOR_WRITER: PASS checks=N errors=0' / 'TB_P10_TENSOR_WRITER: FAIL ...'
# (the aggregate of all runs; the head writer testbench verdict is printed one line before).  With --mutants the last line
# is 'TB_P10_TW_MUTANTS: PASS killed=N/N' / 'FAIL survived=...'.
# Exit status: 0 PASS, 1 FAIL, 2 usage, 3 BLOCKED (tool, vendor model or golden data missing), 4 compile error, 5 no verdict.
set -u
HERE=${0:a:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PRIM=${PRIM:-$GOWIN/simlib/gw5a/prim_sim.v}
PINS=${EITS_PINS:-$ROOT/Verification/pins}
export PYTHONDONTWRITEBYTECODE=1

QUICK=0; SIMS=iverilog,verilator; JOBS=2; CASE=case00; ALSO01=0; REF=0; MUTANTS=0; GEN=1
TW_SRC=("$ROOT/src/rtl_p10/eits_p10_tensor_writer.v" "$ROOT/src/rtl_p10/eits_p10_head_writer.v"); TW_MOD=eits_p10_tensor_writer
HW_SRC="$ROOT/src/rtl_p10/eits_p10_head_writer.v"; HW_MOD=eits_p10_head_writer
OUT=""
while (( $# )); do
  case $1 in
    --quick) QUICK=1; shift;;
    --sim) SIMS=$2; shift 2;;
    --jobs) JOBS=$2; shift 2;;
    --case) CASE=$2; shift 2;;
    --also-case01) ALSO01=1; shift;;
    --reference) REF=1; shift;;
    --mutants) MUTANTS=1; shift;;
    --dut-tw) TW_SRC=(${=2}); shift 2;;
    --dut-tw-module) TW_MOD=$2; shift 2;;
    --dut-hw) HW_SRC=$2; shift 2;;
    --dut-hw-module) HW_MOD=$2; shift 2;;
    --no-gen) GEN=0; shift;;
    -*) print -u2 "unknown option $1 (see the header of $0)"; exit 2;;
    *) OUT=$1; shift;;
  esac
done
[[ -n $OUT ]] || { print -u2 "usage: $0 [options] <OUTDIR>"; exit 2; }
mkdir -p "$OUT" || exit 2
OUT=${OUT:A}
case $OUT in ${ROOT:A}/*|${ROOT:A}) print -u2 "OUTDIR must be outside the package ($ROOT)"; exit 2;; esac
REFDUT="$HERE/p10_tw_ref_dut.v"
if (( REF || MUTANTS )); then
  TW_SRC=("$REFDUT"); TW_MOD=p10_tw_ref_tw; HW_SRC="$REFDUT"; HW_MOD=p10_tw_ref_hw
fi

blocked() { echo "BLOCKED: $1"; echo "TB_P10_TENSOR_WRITER: BLOCKED ($1)"; exit 3; }
(( $+commands[iverilog] && $+commands[vvp] && $+commands[python3] && $+commands[shasum] )) || blocked "iverilog/vvp/python3/shasum missing"
USE_IV=0; USE_VL=0
[[ $SIMS == *iverilog* ]] && USE_IV=1
[[ $SIMS == *verilator* ]] && USE_VL=1
(( USE_VL && ! $+commands[verilator] )) && { echo "NOTE: verilator not found: long suites run on iverilog only (much slower)"; USE_VL=0; USE_IV=1; }
[[ -r $PRIM ]] || blocked "vendor BSRAM model $PRIM missing"
if [[ -r $PINS/prim_sim.sha256 ]]; then
  got=$(shasum -a 256 "$PRIM" | cut -c1-64); want=$(cut -c1-64 "$PINS/prim_sim.sha256")
  [[ $got == $want ]] || blocked "vendor model SHA-256 mismatch (got $got, pinned $want)"
fi
for f in "$HERE/tb_p10_tensor_writer.v" "$HERE/tb_p10_head_writer.v" "$HERE/p10_tw_ddr_model.v" "$HERE/p10_tw_ref_dut.v" \
         "$ROOT/Verification/oracle/p10_tw_ref.py" "$ROOT/src/rtl_canonical/eits_output_store.v" "$ROOT/src/rtl_canonical/eits_output_store_core.v" \
         "$ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py" ${TW_SRC} "$HW_SRC"; do
  [[ -r $f ]] || blocked "missing file $f"
done

CMDS="$OUT/commands.txt"; : > $CMDS
say() { print -r -- "$*" | tee -a $CMDS; }
REF_PY="$ROOT/Verification/oracle/p10_tw_ref.py"
mkdir -p "$OUT/runs" "$OUT/build"

# ------------------------------------------------------------------ vectors
if (( GEN )) && (( ! MUTANTS )) || [[ ! -r $OUT/prog/program.map.json ]]; then
  rm -rf "$OUT/prog"; mkdir -p "$OUT/prog"
  c1=(python3 -B "$ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py" --repo-root "$ROOT" --out "$OUT/prog/program.bundle" --map "$OUT/prog/program.map.json")
  say "CMD: ${c1[*]}"
  "${c1[@]}" > "$OUT/gen_program.log" 2>&1 || { echo "package program generator FAILED (see $OUT/gen_program.log)"; tail -3 "$OUT/gen_program.log"; echo "TB_P10_TENSOR_WRITER: FAIL (vector generation)"; exit 1; }
fi
if (( ! MUTANTS )); then
  c2=(python3 -B "$REF_PY" selfcheck --repo-root "$ROOT" --gen-dir "$OUT/prog" --case $CASE)
  say "CMD: ${c2[*]}"
  "${c2[@]}" > "$OUT/selfcheck.log" 2>&1; rc=$?
  tail -3 "$OUT/selfcheck.log" | tee -a $CMDS
  if (( rc == 3 )); then blocked "golden data not available"; fi
  (( rc == 0 )) || { echo "the independent reference FAILED its own cross-checks (see $OUT/selfcheck.log)"; echo "TB_P10_TENSOR_WRITER: FAIL (reference self check)"; exit 1; }
fi

gen() {   # gen <dir> <set> [extra gen args]
  local d=$1 s=$2; shift 2
  [[ -r $OUT/$d/segs.hex || -r $OUT/$d/hw_cmds.hex ]] && (( ! GEN )) && return 0
  rm -rf "$OUT/$d"
  local c=(python3 -B "$REF_PY" gen --repo-root "$ROOT" --gen-dir "$OUT/prog" --out "$OUT/$d" --set $s --case $CASE "$@")
  say "CMD: ${c[*]}"
  "${c[@]}" > "$OUT/$d.gen.log" 2>&1; local rc=$?
  (( rc == 3 )) && blocked "golden data not available"
  (( rc == 0 )) || { echo "vector generation FAILED for $d (see $OUT/$d.gen.log)"; tail -3 "$OUT/$d.gen.log"; echo "TB_P10_TENSOR_WRITER: FAIL (vector generation $d)"; exit 1; }
}
if (( MUTANTS )); then
  gen vec_pair pair; gen vec_rand rand:30; gen vec_align align; gen vec_headreal headreal; gen vec_headrand headrand:12
  gen vec_hwdir hwdir; gen vec_hwreal hwreal --nodes 59,71,83,39
else
  if (( QUICK )); then
    gen vec_s8real s8real --nodes 47-59,72-83
    gen vec_headreal headreal
    gen vec_rand rand:20; gen vec_headrand headrand:8
    gen vec_hwreal hwreal; gen vec_hwdir hwdir
  else
    gen vec_s8real s8real
    gen vec_headreal headreal
    gen vec_rand rand:60; gen vec_headrand headrand:24
    gen vec_hwreal hwreal; gen vec_hwdir hwdir
  fi
  gen vec_align align; gen vec_edge edge; gen vec_pair pair
  # small sets for the (slow) iverilog runs
  gen vec_q_s8 s8real --nodes 54-57,50
  gen vec_q_head headreal --nodes 59,71,83
  gen vec_q_rand rand:6; gen vec_q_headrand headrand:6
  gen vec_q_hw hwreal --nodes 59,71,83
  if (( ALSO01 )); then
    gen vec_s8real_c1 s8real --case case01
    gen vec_headreal_c1 headreal --case case01
  fi
fi
say "vectors ready in $OUT"

# ------------------------------------------------------------------ file lists (private to this runner)
STORE=("$ROOT/src/rtl_canonical/eits_output_store.v" "$ROOT/src/rtl_canonical/eits_output_store_core.v")
{ print -r -- "$HERE/tb_p10_tensor_writer.v"; print -r -- "$HERE/p10_tw_ddr_model.v"; for f in ${TW_SRC}; do print -r -- "$f"; done
  for f in ${STORE}; do print -r -- "$f"; done; print -r -- "$PRIM"; } > "$OUT/build/tw.f"
{ print -r -- "$HERE/tb_p10_head_writer.v"; print -r -- "$HERE/p10_tw_ddr_model.v"; print -r -- "$HW_SRC"; } > "$OUT/build/hw.f"

# ------------------------------------------------------------------ builds
typeset -A BIN        # name -> executable command prefix
build_iv() {  # build_iv <name> <top> <filelist> <module> [extra iverilog args]
  local n=$1 top=$2 fl=$3 mod=$4; shift 4
  local c=(iverilog -g2012 -Wall -Wno-timescale -DDUT_MODULE=$mod "$@" -s $top -o "$OUT/build/$n.vvp" -f "$fl")
  say "CMD: ${c[*]}"
  "${c[@]}" > "$OUT/build/$n.iverilog.log" 2>&1 || { echo "COMPILE ERROR ($n), see $OUT/build/$n.iverilog.log"; grep -i 'error' "$OUT/build/$n.iverilog.log" | head -8; echo "TB_P10_TENSOR_WRITER: FAIL (compile error $n)"; exit 4; }
  # warnings from the own files only (the canonical RTL and the vendor model are not ours)
  grep -i 'warning' "$OUT/build/$n.iverilog.log" | grep "Verification/engine" | head -5
  BIN[iv_$n]="vvp -n $OUT/build/$n.vvp"
}
build_vl() {  # build_vl <name> <top> <filelist> <module> [extra args]
  local n=$1 top=$2 fl=$3 mod=$4; shift 4
  local c=(verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-WIDTH -Wno-UNOPTFLAT -Wno-MULTIDRIVEN -Wno-BLKANDNBLK
           --top-module $top -DDUT_MODULE=$mod --Mdir "$OUT/build/vl_$n" -o vl_$n "$@" -f "$fl")
  say "CMD: ${c[*]}"
  "${c[@]}" > "$OUT/build/$n.verilator.log" 2>&1 || { echo "VERILATOR BUILD ERROR ($n), see $OUT/build/$n.verilator.log"; grep '%Error' "$OUT/build/$n.verilator.log" | head -5; echo "TB_P10_TENSOR_WRITER: FAIL (verilator build $n)"; exit 4; }
  BIN[vl_$n]="$OUT/build/vl_$n/vl_$n"
}
# the Verilator -f file wants plain paths; the own file lists already are
TOPT=tb_p10_tensor_writer; TOPH=tb_p10_head_writer
if (( USE_IV )); then
  build_iv tw   $TOPT "$OUT/build/tw.f" $TW_MOD
  build_iv tw8k $TOPT "$OUT/build/tw.f" $TW_MOD -P $TOPT.RING_SIZE=8192
  build_iv hw   $TOPH "$OUT/build/hw.f" $HW_MOD
  build_iv hw8k $TOPH "$OUT/build/hw.f" $HW_MOD -P $TOPH.RING_SIZE=8192
fi
if (( USE_VL )); then
  # the four Verilator builds are independent: two at a time
  ( build_vl tw   $TOPT "$OUT/build/tw.f" $TW_MOD ) &
  ( build_vl hw   $TOPH "$OUT/build/hw.f" $HW_MOD ) &
  wait
  ( build_vl tw8k $TOPT "$OUT/build/tw.f" $TW_MOD -GRING_SIZE=8192 ) &
  ( build_vl hw8k $TOPH "$OUT/build/hw.f" $HW_MOD -GRING_SIZE=8192 ) &
  wait
  for n in tw hw tw8k hw8k; do
    [[ -x $OUT/build/vl_$n/vl_$n ]] || { echo "VERILATOR BUILD ERROR ($n): no executable"; echo "TB_P10_TENSOR_WRITER: FAIL (verilator build $n)"; exit 4; }
    BIN[vl_$n]="$OUT/build/vl_$n/vl_$n"
  done
fi

# ------------------------------------------------------------------ run queue
typeset -a RUNS      # "name|tb|bin|args..."
add() { RUNS+=("$*"); }   # add <name> <tb:T|H> <binkey> <args...>

# mutation test ----------------------------------------------------------------------------------------------------
if (( MUTANTS )); then
  typeset -a MLIST
  # mutant : runs that may kill it (tb binkey vec mode profile), tried in order
  MLIST=(
   "1,2,3,4,5,6,8,20|T tw vec_pair vec 1|T tw vec_rand vec 1|T tw vec_align vec 1"
   "7,9,10,11,19,22,23|T tw vec_pair vec 1|T tw vec_rand vec 1"
   "18|T tw vec_pair vec 3"
   "12,13,14,15,16,17,24,25|T tw vec_pair fault 1"
   "21,26|T tw vec_headreal vec 1|T tw vec_headrand vec 1"
   "28,29|T tw vec_pair reset 1"
   "64,65|T tw vec_headrand reset 1 +FSEG=2"
   "30,31,32,33,34,35,36,37,38,39,40,41,42,43,44,45,46,47,48,49,50,51,52,54,55,56,57,58,59,62|H hw8k vec_hwdir dir 1"
   "63|H hw8k vec_hwdir dir 3"
  )
  # control first
  vk="" ; killed=0; total=0; surv=""
  runone() {  # runone <T|H> <binkey> <vec> <mode> <profile> <mut> [extra plusarg]  -> prints verdict line
    local tb=$1 bk=$2 v=$3 md=$4 pr=$5 m=$6 tag=TB_P10_TENSOR_WRITER
    [[ $tb == H ]] && tag=TB_P10_HEAD_WRITER
    local pre=${BIN[vl_$bk]:-${BIN[iv_$bk]}}
    ${=pre} +VECDIR=$OUT/$v +MODE=$md +PROFILE=$pr +MUT=$m ${7:-} 2>&1 | grep "^$tag: " | head -1
  }
  echo "control run (+MUT=0): every suite must PASS"
  cfail=0
  for spec in "T tw vec_pair vec 1" "T tw vec_rand vec 1" "T tw vec_align vec 1" "T tw vec_headreal vec 1" "T tw vec_pair fault 1" "T tw vec_pair reset 1" "T tw vec_headrand reset 1 +FSEG=2" "T tw vec_pair vec 3" "H hw8k vec_hwdir dir 1" "H hw8k vec_hwdir dir 3"; do
    set -- ${=spec}; r=$(runone $1 $2 $3 $4 $5 0 ${6:-})
    echo "  control $spec: ${r:-NO VERDICT}"; [[ $r == *PASS* ]] || cfail=1
  done
  (( cfail )) && { echo "TB_P10_TW_MUTANTS: FAIL (the control run does not pass)"; exit 1; }
  for ent in "${MLIST[@]}"; do
    muts=${ent%%|*}; rest=${ent#*|}
    for m in ${(s:,:)muts}; do
      total=$(( total + 1 )); dead=0
      for spec in ${(s:|:)rest}; do
        set -- ${=spec}; r=$(runone $1 $2 $3 $4 $5 $m ${6:-})
        if [[ $r == *FAIL* ]]; then dead=1; echo "  MUT $m killed by $spec: $r"; break; fi
      done
      if (( dead )); then killed=$(( killed + 1 )); else surv="$surv $m"; echo "  MUT $m SURVIVED"; fi
    done
  done
  if (( killed == total )); then echo "TB_P10_TW_MUTANTS: PASS killed=$killed/$total"; exit 0; fi
  echo "TB_P10_TW_MUTANTS: FAIL killed=$killed/$total survived:$surv"; exit 1
fi

# tensor writer suites -----------------------------------------------------------------------------------------------
PERFARG=(); (( REF )) || PERFARG=(+PERF)
if (( USE_IV )); then
  add "iv_t_q_s8_p0_perf|T|iv_tw|+VECDIR=$OUT/vec_q_s8 +MODE=vec +PROFILE=0 $PERFARG"
  add "iv_t_pair_p1|T|iv_tw|+VECDIR=$OUT/vec_pair +MODE=vec +PROFILE=1"
  add "iv_t_edge_p1|T|iv_tw|+VECDIR=$OUT/vec_edge +MODE=vec +PROFILE=1"
  add "iv_t_q_rand_p2|T|iv_tw|+VECDIR=$OUT/vec_q_rand +MODE=vec +PROFILE=2"
  add "iv_t_q_head_p1|T|iv_tw|+VECDIR=$OUT/vec_q_head +MODE=vec +PROFILE=1 +DUMP=$OUT/runs/iv_ring_q_head.txt"
  add "iv_t_q_headrand_p1|T|iv_tw|+VECDIR=$OUT/vec_q_headrand +MODE=vec +PROFILE=1"
  add "iv_t_q_inj_p1|T|iv_tw|+VECDIR=$OUT/vec_q_rand +MODE=vec +PROFILE=1 +INJ"
  add "iv_t_fault_p1|T|iv_tw|+VECDIR=$OUT/vec_pair +MODE=fault +PROFILE=1"
  add "iv_t_reset_quick|T|iv_tw|+VECDIR=$OUT/vec_pair +MODE=reset +PROFILE=1 +QUICK"
  add "iv_t_ringfull_8k|T|iv_tw8k|+VECDIR=$OUT/vec_q_head +MODE=ringfull +PROFILE=0"
  add "iv_h_real_p1|H|iv_hw|+VECDIR=$OUT/vec_q_hw +MODE=real +PROFILE=1"
  add "iv_h_dir_quick_p1|H|iv_hw8k|+VECDIR=$OUT/vec_hwdir +MODE=dir +PROFILE=1 +QUICK"
fi
if (( USE_VL )); then
  V=vl
  s8profiles=(0 1 2 3); (( QUICK )) && s8profiles=(0 1 3)
  for pr in $s8profiles; do
    pa=""; (( pr == 0 )) && pa="$PERFARG"
    add "vl_t_s8real_p$pr|T|vl_tw|+VECDIR=$OUT/vec_s8real +MODE=vec +PROFILE=$pr $pa"
  done
  add "vl_t_s8real_inj_p1|T|vl_tw|+VECDIR=$OUT/vec_s8real +MODE=vec +PROFILE=1 +INJ"
  (( QUICK )) || add "vl_t_s8real_inj_p2|T|vl_tw|+VECDIR=$OUT/vec_s8real +MODE=vec +PROFILE=2 +INJ"
  for pr in 0 1 2 3; do
    add "vl_t_head_p$pr|T|vl_tw|+VECDIR=$OUT/vec_headreal +MODE=vec +PROFILE=$pr +DUMP=$OUT/runs/vl_ring_head_p$pr.txt"
    add "vl_t_head8k_p$pr|T|vl_tw8k|+VECDIR=$OUT/vec_headreal +MODE=vec +PROFILE=$pr +DUMP=$OUT/runs/vl_ring8k_head_p$pr.txt"
  done
  add "vl_t_head_inj_p1|T|vl_tw|+VECDIR=$OUT/vec_headreal +MODE=vec +PROFILE=1 +INJ"
  for set in align edge rand pair headrand; do
    for pr in 1 2 3; do
      add "vl_t_${set}_p$pr|T|vl_tw|+VECDIR=$OUT/vec_$set +MODE=vec +PROFILE=$pr"
    done
    add "vl_t_${set}_inj_p1|T|vl_tw|+VECDIR=$OUT/vec_$set +MODE=vec +PROFILE=1 +INJ"
  done
  for pr in 0 1 2; do add "vl_t_fault_p$pr|T|vl_tw|+VECDIR=$OUT/vec_pair +MODE=fault +PROFILE=$pr"; done
  add "vl_t_reset_p1|T|vl_tw|+VECDIR=$OUT/vec_pair +MODE=reset +PROFILE=1"
  add "vl_t_reset_p2|T|vl_tw|+VECDIR=$OUT/vec_pair +MODE=reset +PROFILE=2"
  add "vl_t_ringfull_8k|T|vl_tw8k|+VECDIR=$OUT/vec_headreal +MODE=ringfull +PROFILE=0"
  if (( ALSO01 )); then
    add "vl_t_s8real_c1_p1|T|vl_tw|+VECDIR=$OUT/vec_s8real_c1 +MODE=vec +PROFILE=1"
    add "vl_t_head_c1_p1|T|vl_tw|+VECDIR=$OUT/vec_headreal_c1 +MODE=vec +PROFILE=1 +DUMP=$OUT/runs/vl_ring_head_c1.txt"
  fi
  # head writer suites
  for pr in 0 1 2 3; do
    add "vl_h_real_p$pr|H|vl_hw|+VECDIR=$OUT/vec_hwreal +MODE=real +PROFILE=$pr +PASSES=3"
    add "vl_h_dir_p$pr|H|vl_hw8k|+VECDIR=$OUT/vec_hwdir +MODE=dir +PROFILE=$pr"
    add "vl_h_rand_p$pr|H|vl_hw8k|+VECDIR=$OUT/vec_hwdir +MODE=rand +PROFILE=$pr +SEED=7"
  done
  add "vl_h_real8k_p1|H|vl_hw8k|+VECDIR=$OUT/vec_hwreal +MODE=real +PROFILE=1 +PASSES=2"
fi

typeset -a RES      # "name|verdict|checks|errors|rc|tb"
runit() {   # runit <spec>   (runs in the background, writes <log> and <log>.rc)
  local spec=$1 name tb bk args
  name=${spec%%|*}; spec=${spec#*|}; tb=${spec%%|*}; spec=${spec#*|}; bk=${spec%%|*}; args=${spec#*|}
  local pre=${BIN[$bk]}
  local log="$OUT/runs/$name.log"
  ( cd "$OUT" && ${=pre} ${=args} > "$log" 2>&1; echo $? > "$log.rc" )
}
total=${#RUNS}
say "running $total simulations ($JOBS in parallel)"
i=1
while (( i <= total )); do
  batch=()
  for (( j = 0; j < JOBS && i <= total; j++, i++ )); do batch+=("$RUNS[$i]"); done
  for s in "${batch[@]}"; do runit "$s" & done
  wait
  for s in "${batch[@]}"; do
    name=${s%%|*}; tb=${${s#*|}%%|*}
    log="$OUT/runs/$name.log"; rc=$(cat "$log.rc" 2>/dev/null || echo 99)
    tag=TB_P10_TENSOR_WRITER; [[ $tb == H ]] && tag=TB_P10_HEAD_WRITER
    line=$(grep -E "^$tag: (PASS|FAIL)" "$log" | tail -1)
    nver=$(grep -cE "^$tag: (PASS|FAIL)" "$log")
    v="NOVERDICT"; ck=0; er=0
    if (( nver == 1 )) && [[ -n $line ]]; then
      v=${${line#$tag: }%% *}
      ck=$(print -r -- $line | sed -n 's/.*checks=\([0-9]*\).*/\1/p'); er=$(print -r -- $line | sed -n 's/.*errors=\([0-9]*\).*/\1/p')
      [[ $v == PASS && $rc -ne 0 ]] && v="INCONSISTENT"
      [[ $v == FAIL && $rc -eq 0 ]] && v="INCONSISTENT"
    fi
    RES+=("$name|$v|${ck:-0}|${er:-0}|$rc|$tb")
    printf "  %-26s %-12s checks=%-9s errors=%-6s rc=%s\n" "$name" "$v" "${ck:-0}" "${er:-0}" "$rc" | tee -a $CMDS
    if [[ $v != PASS ]]; then grep -vE '^(WARNING|- |%)' "$log" | grep -E 'TW:|HW:|DDR\(|FAIL|FATAL' | awk '!s[$0]++' | head -6 | sed 's/^/      /'; fi
  done
done

# ------------------------------------------------------------------ post checks of the ring dumps (reassembly == golden)
post_fail=0
for d in "$OUT"/runs/*ring*head*.txt(N); do
  [[ -s $d ]] || continue
  cc=$CASE; [[ ${d:t} == *_c1.txt ]] && cc=case01
  r=$(python3 -B "$REF_PY" checkring --repo-root "$ROOT" --gen-dir "$OUT/prog" --case $cc --dump "$d" 2>&1 | tail -1)
  printf "  checkring %-40s %s\n" "${d:t}" "$r" | tee -a $CMDS
  [[ $r == *PASS* ]] || post_fail=1
done

# ------------------------------------------------------------------ verdict
tc=0; te=0; hc=0; he=0; nfail=0
for r in "${RES[@]}"; do
  f=("${(@s:|:)r}"); v=$f[2]; ck=$f[3]; er=$f[4]; tb=$f[6]
  [[ $v == PASS ]] || { nfail=$(( nfail + 1 )); (( er == 0 )) && er=1; }
  if [[ $tb == H ]]; then hc=$(( hc + ck )); he=$(( he + er )); else tc=$(( tc + ck )); te=$(( te + er )); fi
done
(( post_fail )) && { nfail=$(( nfail + 1 )); te=$(( te + 1 )); }
nrun=${#RES}
(( nrun > 0 )) || { echo "TB_P10_TENSOR_WRITER: FAIL (no run)"; exit 5; }
if (( he == 0 )); then echo "TB_P10_HEAD_WRITER: PASS checks=$hc errors=0"; else echo "TB_P10_HEAD_WRITER: FAIL checks=$hc errors=$he"; fi
if (( nfail == 0 )); then
  echo "TB_P10_TENSOR_WRITER: PASS checks=$(( tc + hc )) errors=0"
  exit 0
fi
echo "TB_P10_TENSOR_WRITER: FAIL checks=$(( tc + hc )) errors=$(( te + he )) failed_runs=$nfail of $nrun"
exit 1
