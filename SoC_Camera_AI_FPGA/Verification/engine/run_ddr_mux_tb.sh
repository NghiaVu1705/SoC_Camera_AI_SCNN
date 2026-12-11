#!/bin/zsh
# run_ddr_mux_tb.sh - run the INDEPENDENT testbench of eits_p10_ddr_mux + eits_p10_dp_reset (block DM, WP4, contract S7.1).
#
# Written by the DV engineer from the contract only (the author's RTL body, testbench and tools are not read).
# Everything is generated into and built in <OUTDIR> (never inside the package):
#   gen       the Python reference (Verification/engine/p10_dm_ref.py) selftest + vectors (scripts, expected chains/images,
#             dp_reset stimulus and masks, known answers)
#   main      iverilog build of tb_p10_ddr_mux.v (+ p10_dm_mem_model.v) against the DUT and one run of every phase with the
#             full +NBEATS (default 10^6 read beats and 10^6 write beats)
#   variants  parameter variants of the DUT (R0 bypass, small caps, TAG_DEPTH 5, MAX_BEATS 4 / 255, WR_CAP 1, CHECK_PROTO 0 ...)
#             with their own vectors, short vectors (20k beats)
#   mutants   +MUT=<id>: one port-level fault injected into the DUT outputs; every mutant must make the testbench FAIL
#   vl        Verilator build (--binary --timing) and the full run again (all phases but the 4-state X-drive phase)
#   area      yosys synth_gowin cell counts of both modules (planning cross-check of the contract limit 1.5k LUT)
# usage: run_ddr_mux_tb.sh [options] <OUTDIR outside the package> [steps...]     default steps: gen main variants
#   --nbeats N       beats per direction of the big phases (default 1000000)     --seed S   (default 1)
#   --quick          nbeats 20000 and fewer abort/reset events (about 10 minutes)
#   --dut-src FILE   DUT source (default src/rtl_p10/eits_p10_ddr_mux.v)           --dut-module NAME (default eits_p10_ddr_mux)
#   --phases HEX     phase mask of the main run (default 1FFF: 1 DIR 2 HOL 4 CAPS 8 THR 10 ERR 20 BIG 40 FAULT 80 ABORT
#                    100 RESET 200 PROBE 400 XDRIVE 800 R0ADV 1000 REAL)
#   -j N             parallel simulations (1 or 2, default 2)
#   --variant-filter RE   run only the variants whose name matches the regular expression RE
# The last stdout line is the verdict: 'TB_P10_DDR_MUX: PASS checks=N errors=0' or 'TB_P10_DDR_MUX: FAIL ...'.
# Exit status 0 = PASS, 1 = FAIL, 2 = usage, 3 = BLOCKED (tool missing), 4 = compile error.
set -u
HERE=${0:a:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
E=$HERE
RTL=$ROOT/src/rtl_p10
VFILT=''; NB=1000000; SEED=1; QUICK=0; DUTSRC=$RTL/eits_p10_ddr_mux.v; DUTMOD=eits_p10_ddr_mux; PH=1FFF; JOBS=2
OUT=""; STEPS=()
while (( $# )); do
  case $1 in
    --nbeats) NB=$2; shift 2;;
    --seed) SEED=$2; shift 2;;
    --quick) QUICK=1; NB=20000; shift;;
    --dut-src) DUTSRC=$2; shift 2;;
    --dut-module) DUTMOD=$2; shift 2;;
    --phases) PH=$2; shift 2;;
    -j) JOBS=$2; shift 2;;
    --variant-filter) VFILT=$2; shift 2;;
    -*) print -u2 "unknown option $1 (see the header of $0)"; exit 2;;
    *) if [[ -z $OUT ]]; then OUT=$1; else STEPS+=($1); fi; shift;;
  esac
done
[[ -n $OUT ]] || { print -u2 "usage: $0 [options] <OUTDIR> [steps]"; exit 2; }
(( ${#STEPS} )) || STEPS=(gen main variants)
mkdir -p "$OUT" || exit 2
OUT=${OUT:A}
case $OUT in ${ROOT:A}/*|${ROOT:A}) print -u2 "OUTDIR must be outside the package ($ROOT)"; exit 2;; esac
for t in iverilog vvp python3; do
  (( $+commands[$t] )) || { echo "BLOCKED: $t not found in PATH"; echo "TB_P10_DDR_MUX: BLOCKED (missing $t)"; exit 3; }
done
DPR=$RTL/eits_p10_dp_reset.v
FILT='Not enough words in the file for the requested range'
FAILS=()
MAINVERDICT=""

has() { local s; for s in $STEPS; do [[ $s == $1 ]] && return 0; done; return 1; }

# build_iv <dir> <extra iverilog args...>
build_iv() {
  local d=$1; shift
  mkdir -p $d
  iverilog -g2012 -Wall -Wno-timescale -I $E -DDUT_MOD=$DUTMOD -s tb_p10_ddr_mux -o $d/tb.vvp "$@" \
    $E/tb_p10_ddr_mux.v $E/p10_dm_mem_model.v $DUTSRC $DPR > $d/build.log 2>&1
  local rc=$?
  (( rc == 0 )) || { echo "COMPILE ERROR ($d/build.log)"; tail -20 $d/build.log; return 4; }
  return 0
}

# run_iv <dir> <vecdir> <nbeats> <extra plusargs...>   -> verdict line in $d/run.log, rc = vvp status
run_iv() {
  local d=$1 v=$2 n=$3; shift 3
  vvp -n $d/tb.vvp +VECDIR=$v +NBEATS=$n +SEED=$SEED "$@" 2>&1 | grep -v "$FILT" > $d/run.log
  local rc=${pipestatus[1]}
  echo $rc > $d/rc
  return $rc
}

verdict_of() { grep -h 'TB_P10_DDR_MUX: \(PASS\|FAIL\)' $1/run.log | tail -1; }

# ----------------------------------------------------------------------------------------------------------- gen
if has gen; then
  echo "== gen: python3 -B $E/p10_dm_ref.py selftest / gen --nbeats $NB --seed $SEED"
  python3 -B $E/p10_dm_ref.py selftest || { echo "TB_P10_DDR_MUX: FAIL (python reference selftest)"; exit 1; }
  mkdir -p $OUT/real
  python3 -B $ROOT/firmware/target/ae350_smoke/tools/gen_p10_program.py --repo-root $ROOT --out $OUT/real/program.bundle --map $OUT/real/program.map.json > $OUT/real/prog.log 2>&1 \
    && python3 -B $RTL/tools/gen_p10_records.py --repo-root $ROOT --program-bundle $OUT/real/program.bundle --out $OUT/real/records.bundle --map $OUT/real/records.map.json > $OUT/real/rec.log 2>&1 \
    || { echo "BLOCKED: package program/record generators failed ($OUT/real/prog.log, rec.log)"; echo "TB_P10_DDR_MUX: BLOCKED (package generators)"; exit 3; }
  python3 -B $E/p10_dm_ref.py realstats --real-dir $OUT/real || { echo "TB_P10_DDR_MUX: FAIL (contract S2.1 4 KiB statistics not reproduced)"; exit 1; }
  python3 -B $E/p10_dm_ref.py gen --out $OUT/vec --nbeats $NB --seed $SEED --max-beats 16 --r0-depth 16 --dpr-cycles 60000 --real-dir $OUT/real > $OUT/gen.log 2>&1 \
    || { cat $OUT/gen.log; echo "TB_P10_DDR_MUX: FAIL (vector generation)"; exit 1; }
  cat $OUT/gen.log
fi

# ----------------------------------------------------------------------------------------------------------- main
if has main; then
  echo "== main: iverilog -g2012 -Wall -Wno-timescale -I $E -DDUT_MOD=$DUTMOD tb_p10_ddr_mux.v p10_dm_mem_model.v $DUTSRC $DPR   (log $OUT/main/run.log)"
  build_iv $OUT/main || { echo "TB_P10_DDR_MUX: FAIL (compile)"; exit 4; }
  run_iv $OUT/main $OUT/vec $NB +PHASES=$PH
  MAINVERDICT=$(verdict_of $OUT/main)
  echo "   main run: ${MAINVERDICT:-no verdict} (rc $(cat $OUT/main/rc))"
  [[ $MAINVERDICT == *PASS* ]] || FAILS+=(main)
fi

# ----------------------------------------------------------------------------------------------------------- variants
# name | iverilog -P overrides | generator args | phase mask
VARIANTS=(
  "r0bypass|R0_FIFO_DEPTH=0|--r0-depth 0|9FD"
  "smallcaps|CAP1=2 CAP2=3 CAP3=2 CAP4=2 TAG_DEPTH=5 WR_CAP=3|--r0-depth 16|9FD"
  "r0fifo4|R0_FIFO_DEPTH=4|--r0-depth 4|BFF"
  "maxb4|MAX_BEATS=4 R0_FIFO_DEPTH=4|--max-beats 4 --r0-depth 4|BFF"
  "maxb255|MAX_BEATS=255|--max-beats 255 --r0-depth 16|0FF"
  "minimal|CAP0=1 CAP1=1 CAP2=1 CAP3=1 CAP4=1 TAG_DEPTH=1 WR_CAP=1|--r0-depth 16|9FD"
  "r0bypass_cap2|R0_FIFO_DEPTH=0 CAP0=2 TAG_DEPTH=8|--r0-depth 0|9FD"
  "noproto|CHECK_PROTO=0|--r0-depth 16|9BF"
  "maxcaps|CAP1=63 CAP2=63 CAP3=63 CAP4=63 TAG_DEPTH=63 WR_CAP=63|--r0-depth 16|9FD"
  "r0fifo2|R0_FIFO_DEPTH=2|--r0-depth 2|BFF"
  "maxb1|MAX_BEATS=1 R0_FIFO_DEPTH=2|--max-beats 1 --r0-depth 2|BF7"
)
if has variants; then
  echo "== variants (short vectors, 20k beats)"
  mkdir -p $OUT/var
  python3 -B $E/p10_dm_ref.py gen --out $OUT/vec_q --nbeats 20000 --seed $SEED --max-beats 16 --r0-depth 16 --dpr-cycles 60000 > $OUT/vec_q.log 2>&1
  typeset -a pids
  for v in $VARIANTS; do
    name=${v%%|*}; rest=${v#*|}; ovr=${rest%%|*}; rest=${rest#*|}; gargs=${rest%%|*}; mask=${rest#*|}
    [[ -z $VFILT || $name =~ $VFILT ]] || continue
    (
      d=$OUT/var/$name
      mkdir -p $d
      python3 -B $E/p10_dm_ref.py gen --out $d/vec --nbeats 20000 --seed $SEED ${=gargs} --dpr-cycles 60000 > $d/gen.log 2>&1
      pargs=()
      for o in ${=ovr}; do pargs+=(-Ptb_p10_ddr_mux.$o); done
      build_iv $d $pargs > $d/b.log 2>&1 || { echo "variant $name: COMPILE ERROR" > $d/result; exit 0; }
      run_iv $d $d/vec 20000 +PHASES=$mask
      echo "variant $name [$ovr] phases $mask: $(verdict_of $d) (rc $(cat $d/rc))" > $d/result
    ) &
    pids+=($!)
    while (( ${#${(k)jobstates}} >= JOBS )); do sleep 2; done
  done
  wait
  for v in $VARIANTS; do
    name=${v%%|*}
    [[ -z $VFILT || $name =~ $VFILT ]] || continue
    r=$(cat $OUT/var/$name/result 2>/dev/null)
    echo "   $r"
    [[ $r == *PASS* ]] || FAILS+=(variant:$name)
  done
fi

# ----------------------------------------------------------------------------------------------------------- mutants
# id:phasemask  (every mutant must be killed)
MUTS=(1:1 2:1 3:1 4:10 5:1 6:1 7:1 8:1 9:1 10:1 11:1 12:1 13:1 14:1 15:1 16:1 17:1 18:10 19:1 20:1 21:1 22:40 23:1 24:1 25:2 26:1 27:1 28:80 29:1 30:1 31:1 32:1 33:1 34:80 35:80 36:200 37:200 38:80 39:80 40:40)
if has mutants; then
  echo "== mutants: port-level faults injected into the DUT outputs (+MUT=id), every one must be killed"
  [[ -d $OUT/vec_q ]] || python3 -B $E/p10_dm_ref.py gen --out $OUT/vec_q --nbeats 20000 --seed $SEED --dpr-cycles 60000 > $OUT/vec_q.log 2>&1
  build_iv $OUT/mut || { echo "TB_P10_DDR_MUX: FAIL (compile)"; exit 4; }
  survivors=()
  for m in $MUTS; do
    id=${m%%:*}; mask=${m#*:}
    ( vvp -n $OUT/mut/tb.vvp +VECDIR=$OUT/vec_q +NBEATS=20000 +SEED=$SEED +PHASES=$mask +MUT=$id +MAXERR=2 2>&1 | grep -v "$FILT" > $OUT/mut/m$id.log; echo ${pipestatus[1]} > $OUT/mut/m$id.rc ) &
    while (( ${#${(k)jobstates}} >= JOBS )); do sleep 1; done
  done
  wait
  killed=0
  for m in $MUTS; do
    id=${m%%:*}
    if [[ $(cat $OUT/mut/m$id.rc) != 0 ]] && grep -q 'ERROR #1' $OUT/mut/m$id.log; then
      killed=$((killed+1)); echo "   mutant $id killed: $(grep -m1 'ERROR #1' $OUT/mut/m$id.log | sed 's/.*code=/code=/' | cut -c1-70)"
    else
      survivors+=($id); echo "   mutant $id SURVIVED (log $OUT/mut/m$id.log)"
    fi
  done
  echo "   mutants killed: $killed of ${#MUTS}"
  (( ${#survivors} == 0 )) || FAILS+=(mutants:${(j:,:)survivors})
fi

# ----------------------------------------------------------------------------------------------------------- Verilator
if has vl; then
  (( $+commands[verilator] )) || { echo "BLOCKED: verilator not found"; FAILS+=(vl:blocked); }
  if (( $+commands[verilator] )); then
    VPH=$(printf '%X' $(( 0x$PH & ~0x400 )))
    echo "== vl: verilator --binary --timing ... (log $OUT/vl/run.log), phases $VPH"
    mkdir -p $OUT/vl
    verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-MULTIDRIVEN -Wno-BLKANDNBLK -Wno-INITIALDLY \
      -O1 -CFLAGS -O1 -DDUT_MOD=$DUTMOD --top-module tb_p10_ddr_mux --Mdir $OUT/vl -o tbv -I$E \
      $E/tb_p10_ddr_mux.v $E/p10_dm_mem_model.v $DUTSRC $DPR > $OUT/vl/build.log 2>&1 || { tail -20 $OUT/vl/build.log; FAILS+=(vl:build); }
    if [[ -x $OUT/vl/tbv ]]; then
      $OUT/vl/tbv +VECDIR=$OUT/vec +NBEATS=$NB +SEED=$SEED +PHASES=$VPH 2>&1 | grep -v "$FILT" > $OUT/vl/run.log
      vrc=${pipestatus[1]}
      echo "   verilator run: $(verdict_of $OUT/vl) (rc $vrc)"
      [[ $(verdict_of $OUT/vl) == *PASS* ]] || FAILS+=(vl)
    fi
  fi
fi

# ----------------------------------------------------------------------------------------------------------- area
# yosys 0.67 synth_gowin cannot map a memory that carries the vendor attribute syn_ramstyle="distributed_ram" (ERROR: no valid
# mapping found): the unmodified source is tried first, then a scratch copy (in OUTDIR) with that attribute text removed.
area_one() {   # <module> <source> <tag>
  local m=$1 src=$2 tag=$3
  yosys -p "read_verilog -sv $src; hierarchy -top $m; synth_gowin -top $m -nowidelut; stat" > $OUT/area/$m.$tag.log 2>&1
  if grep -q '^ERROR' $OUT/area/$m.$tag.log; then
    echo "   $m [$tag]: $(grep -m1 '^ERROR' $OUT/area/$m.$tag.log)"
  else
    local lut=$(awk '/Printing statistics/ && !done {p=1} /=== design hierarchy ===/ {p=0; done=1} p && /^ +[0-9]+ +LUT[1-4]$/{s+=$1} END{print s+0}' $OUT/area/$m.$tag.log)
    local alu=$(awk '/Printing statistics/ && !done {p=1} /=== design hierarchy ===/ {p=0; done=1} p && /^ +[0-9]+ +ALU$/{s+=$1} END{print s+0}' $OUT/area/$m.$tag.log)
    local ff=$(awk '/Printing statistics/ && !done {p=1} /=== design hierarchy ===/ {p=0; done=1} p && /^ +[0-9]+ +DFF[A-Z]*$/{s+=$1} END{print s+0}' $OUT/area/$m.$tag.log)
    local ram=$(awk '/Printing statistics/ && !done {p=1} /=== design hierarchy ===/ {p=0; done=1} p && /^ +[0-9]+ +RAM16SDP[0-9]$/{s+=$1} END{print s+0}' $OUT/area/$m.$tag.log)
    local bram=$(awk '/Printing statistics/ && !done {p=1} /=== design hierarchy ===/ {p=0; done=1} p && /^ +[0-9]+ +(SDPB|DPB|SP|pROM)[A-Z0-9]*$/{s+=$1} END{print s+0}' $OUT/area/$m.$tag.log)
    echo "   $m [$tag]: LUT1-4 $lut, ALU $alu, DFF* $ff, RAM16SDP* $ram, BSRAM $bram"
  fi
}
if has area; then
  if (( $+commands[yosys] )); then
    echo "== area: yosys synth_gowin -nowidelut (planning estimate, GowinSynthesis is run later by the coordinator; contract limit 1.5k LUT)"
    mkdir -p $OUT/area
    area_one $DUTMOD $DUTSRC asis
    sed -e 's/(\* syn_ramstyle = "distributed_ram" \*)//' -e 's#/\* synthesis syn_ramstyle="distributed_ram" \*/##' $DUTSRC > $OUT/area/dut_noattr.v
    area_one $DUTMOD $OUT/area/dut_noattr.v noattr
    area_one eits_p10_dp_reset $DPR asis
  else
    echo "BLOCKED(area): yosys not found"
  fi
fi

# ----------------------------------------------------------------------------------------------------------- verdict
echo "== summary: steps ${STEPS}; failures: ${FAILS:-none}"
if (( ${#FAILS} == 0 )); then
  if [[ -n $MAINVERDICT ]]; then echo $MAINVERDICT; else echo "TB_P10_DDR_MUX: PASS (steps ${STEPS}, no main run)"; fi
  exit 0
fi
if [[ -n $MAINVERDICT && $MAINVERDICT == *FAIL* ]]; then
  echo $MAINVERDICT
else
  echo "TB_P10_DDR_MUX: FAIL checks=0 errors=${#FAILS} (failed steps: ${FAILS})"
fi
exit 1
