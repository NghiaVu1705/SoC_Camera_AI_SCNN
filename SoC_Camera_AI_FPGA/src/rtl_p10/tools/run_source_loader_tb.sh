#!/bin/zsh
# Reproducible runner of the source loader verification (RTL Plan P12-04, Verification Plan VM-15).
# Nothing is written into the package: every product (bundles, vectors, simulator images, logs, lint and
# synthesis reports) lives below <OUTDIR>, which must be outside the package.
#
# usage: run_source_loader_tb.sh [options] <OUTDIR>
#   --quick          one pass on a quick vector set (2 real loads per node + 40 synthetic loads), Verilator
#                    and Icarus, SLOTS=12 and 8, no flow cases, no yosys (debug, a few minutes)
#   --no-flow --no-lint --no-yosys --no-anchor --no-icarus   skip the respective step
#   --mutants        also run the mutation check (deliberate single-point RTL faults, Verilator builds, default + stress run)
#   --repo-root DIR  package SoC_Camera_AI_FPGA (default: three levels above this script)
#   --reuse-bundle DIR  reuse <DIR>/program.bundle instead of regenerating the bundle
# Steps (each logged to <OUTDIR>/logs/NN_<name>.log, summary in <OUTDIR>/summary.txt):
#   1 bundle   firmware/target/ae350_smoke/tools/gen_p10_bundle.sh -> program.bundle (454,448 B, version 2)
#   2 vectors  source_loader_vectors.py -> sl_jobs.txt: the 2,296 real pool loads of the 3,939 commands +
#              synthetic edge cases + tiny-job bursts (a second set with --max-wp 34 for MAXW=17, a quick set)
#   3 anchor   source_loader_anchor.py: the D.12 reference == gen_case.py src_image on the 21 audit cases
#   4 build    Verilator --binary --timing (bulk runs: real eits_source_hub + eits_source_pool on the vendor
#              prim_sim.v) and Icarus (quick set, canonical-flow TB)
#   5 runs     TB main (pipelined jobs, 2 in flight, directed faults, reset recovery), serial (isolated T_load
#              bound check), DDR latency 4/8/12/16 cycles (= L_UI 0/8/16/24), random return/request stalls with
#              delayed free pulses, SLOTS=8, MAXW=17, INIT_SWEEP=0; Icarus short set == Verilator short set
#   6 flow     tb_eits_p10_source_loader_flow: the 21 audit cases (2 packed-S1 cases in the real node-10
#              geometry) with the canonical parent/tile controller/hub/bank/numeric domain, serial and
#              -DPREFETCH (next pool loaded during compute), bit-exact against the conv oracle; Icarus runs
#              every case/variant (+ SLOTS=8 with the reset sweep on 3 cases), Verilator repeats the 42
#              serial/PREFETCH runs and must give the same verdict and the same loads/T_load line
#   7 lint     verilator --lint-only -Wall on the loader (SLOTS 12/8, MAXW 20/17, INIT_SWEEP 1/0)
#   8 yosys    synth_gowin LUT/ALU/FF/DSP estimate (planning numbers; GowinSynthesis is run by the coordinator)
#   9 mutants  (--mutants) source_loader_mutants.py
# Exit status 0 only when every selected step passed; BLOCKED (exit 3) if a tool is missing.
set -u
export PYTHONDONTWRITEBYTECODE=1
HERE=${0:A:h}
ROOT=${HERE:h:h:h}
QUICK=0 DO_FLOW=1 DO_LINT=1 DO_YOSYS=1 DO_ANCHOR=1 DO_ICARUS=1 DO_MUT=0 REUSE=""
OUT=""
while (( $# )); do
  case $1 in
    --quick) QUICK=1; DO_FLOW=0; DO_YOSYS=0; shift ;;
    --no-flow) DO_FLOW=0; shift ;;
    --no-lint) DO_LINT=0; shift ;;
    --no-yosys) DO_YOSYS=0; shift ;;
    --no-anchor) DO_ANCHOR=0; shift ;;
    --no-icarus) DO_ICARUS=0; shift ;;
    --mutants) DO_MUT=1; shift ;;
    --repo-root) ROOT=$2; shift 2 ;;
    --reuse-bundle) REUSE=$2; shift 2 ;;
    -h|--help) sed -n '2,/^set -u/p' $0 | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) print -u2 "unknown option $1"; exit 2 ;;
    *) OUT=$1; shift ;;
  esac
done
[[ -n $OUT ]] || { print -u2 "usage: $0 [options] <OUTDIR>"; exit 2; }
for t in python3 verilator; do
  (( $+commands[$t] )) || { print "BLOCKED: $t not found in PATH"; exit 3; }
done
(( DO_ICARUS || DO_FLOW )) && { for t in iverilog vvp; do (( $+commands[$t] )) || { print "BLOCKED: $t not found in PATH"; exit 3; }; done; }
ROOT=${ROOT:A}
PKG=${ROOT:h}
mkdir -p $OUT; OUT=${OUT:A}
case $OUT in $PKG|$PKG/*) print -u2 "refusing to write inside the package: $OUT"; exit 2 ;; esac
mkdir -p $OUT/logs
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PRIM=$GOWIN/simlib/gw5a/prim_sim.v
P10=$ROOT/src/rtl_p10
CANON=$ROOT/src/rtl_canonical
TOOLS=$P10/tools
[[ -r $PRIM ]] || { print "BLOCKED: vendor model $PRIM not found"; exit 3; }
SUM=$OUT/summary.txt
: > $SUM
RC=0
say() { print -r -- "$*" | tee -a $SUM; }
step() { say "== $*"; }
fail() { say "$*"; RC=1; }

RTL=($P10/eits_p10_source_loader.v $P10/eits_p10_source_loader_slot.v)
HUBF=($CANON/eits_source_hub.v $CANON/eits_source_pool.v $CANON/eits_source_vector_reader.v
      $CANON/eits_stem_row_formatter.v $CANON/eits_dw_row_formatter.v $CANON/eits_ocr_chunk_formatter.v $PRIM)
FLOWF=($CANON/eits_conv_parent_adapter.v $CANON/eits_conv_tile_controller.v $CANON/eits_source_hub.v
       $CANON/eits_source_pool.v $CANON/eits_source_vector_reader.v $CANON/eits_stem_row_formatter.v
       $CANON/eits_dw_row_formatter.v $CANON/eits_ocr_chunk_formatter.v $CANON/eits_weight_bank.v
       $CANON/eits_weight_bank_core_guarded.v $CANON/eits_shared_numeric_domain.v $CANON/eits_compute_array.v
       $CANON/eits_mac_pe.v $CANON/eits_dot16.v $CANON/eits_requant_lane.v $CANON/eits_rq_transaction_shim.v $PRIM)
TB=$P10/tb/tb_eits_p10_source_loader.v
TBF=$P10/tb/tb_eits_p10_source_loader_flow.v

# ---------------------------------------------------------------- 1 bundle
step "1 bundle"
if [[ -n $REUSE ]]; then
  BUNDLE=${REUSE:A}
else
  BUNDLE=$OUT/bundle
  sh $ROOT/firmware/target/ae350_smoke/tools/gen_p10_bundle.sh --no-c-check --no-repro $BUNDLE > $OUT/logs/01_bundle.log 2>&1 \
    || { say "BUNDLE: FAIL (see $OUT/logs/01_bundle.log)"; exit 1; }
fi
[[ -r $BUNDLE/program.bundle ]] || { say "BUNDLE: FAIL no program.bundle in $BUNDLE"; exit 1; }
say "BUNDLE: $(wc -c < $BUNDLE/program.bundle | tr -d ' ') B program.bundle ($BUNDLE)"

# ---------------------------------------------------------------- 2 vectors
step "2 vectors"
genvec() { # genvec <dir> <args...>
  local d=$1; shift
  python3 -B $TOOLS/source_loader_vectors.py --repo-root $ROOT --program-bundle $BUNDLE/program.bundle --out $d "$@" \
    > $OUT/logs/02_vectors_${d:t}.log 2>&1 || { fail "VECTORS ${d:t}: FAIL (see $OUT/logs/02_vectors_${d:t}.log)"; return 1; }
  say "VECTORS ${d:t}: $(head -1 $d/sl_summary.txt)"
}
genvec $OUT/vec_quick --per-node 2 --extra 40 || exit 1
genvec $OUT/vec_ic --per-node 1 --extra 8 || exit 1
if (( ! QUICK )); then
  genvec $OUT/vec_full --extra 400 || exit 1
  genvec $OUT/vec_w34 --extra 400 --max-wp 34 || exit 1
fi

# ---------------------------------------------------------------- 3 anchor
if (( DO_ANCHOR )); then
  step "3 anchor (pool_image vs gen_case.py src_image)"
  python3 -B $TOOLS/source_loader_anchor.py --repo-root $ROOT > $OUT/logs/03_anchor.log 2>&1
  if (( $? == 0 )); then say "$(tail -1 $OUT/logs/03_anchor.log)"; else fail "ANCHOR: FAIL (see $OUT/logs/03_anchor.log)"; fi
fi

# ---------------------------------------------------------------- 4 build
step "4 build"
vl_build() { # vl_build <tag> <top> <verilator args...> -- <files...>
  local tag=$1 top=$2; shift 2
  local -a vargs files
  while [[ $1 != -- ]]; do vargs+=($1); shift; done
  shift; files=($@)
  verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-WIDTH --top-module $top \
    -Mdir $OUT/vl_$tag -o tb -j 2 $vargs $files > $OUT/logs/04_build_vl_$tag.log 2>&1 \
    && say "BUILD vl_$tag: ok" || { fail "BUILD vl_$tag: FAIL (see $OUT/logs/04_build_vl_$tag.log)"; return 1; }
}
vl_build hub12 tb_eits_p10_source_loader -- $TB $RTL $HUBF || exit 1
vl_build hub8 tb_eits_p10_source_loader -GSLOTS=8 -- $TB $RTL $HUBF
if (( ! QUICK )); then
  vl_build hub17 tb_eits_p10_source_loader -GMAXW=17 -- $TB $RTL $HUBF
  vl_build hubns tb_eits_p10_source_loader -GINIT_SWEEP=0 -- $TB $RTL $HUBF
fi
if (( DO_ICARUS )); then
  iverilog -g2012 -Wno-timescale -s tb_eits_p10_source_loader -o $OUT/ic_hub12.vvp $TB $RTL $HUBF > $OUT/logs/04_build_ic_hub12.log 2>&1 \
    && say "BUILD ic_hub12: ok" || fail "BUILD ic_hub12: FAIL (see $OUT/logs/04_build_ic_hub12.log)"
fi

# ---------------------------------------------------------------- 5 runs
step "5 testbench runs"
run_tb() { # run_tb <name> <binary> <vecdir> <plusargs...>   (binary: Verilator executable or a .vvp image)
  local name=$1 bin=$2 vec=$3; shift 3
  local log=$OUT/logs/05_$name.log
  if [[ $bin == *.vvp ]]; then ( cd $OUT && vvp -n $bin +VECDIR=$vec "$@" ) > $log 2>&1
  else ( cd $OUT && $bin +VECDIR=$vec "$@" ) > $log 2>&1; fi
  local rc=$?
  local verdict=$(grep -E "^TB_P10_SOURCE_LOADER: (PASS|FAIL)" $log | tail -1)
  if (( rc == 0 )) && [[ $verdict == *PASS* ]]; then say "RUN $name: $verdict"
  else fail "RUN $name: FAIL rc=$rc ${verdict:-no verdict} (see $log)"; fi
  grep -E "SLOTS=|loads verified|T_load max|CLASS " $log | sed "s/^TB_P10_SOURCE_LOADER: /    [$name] /" | tee -a $SUM
}
if (( QUICK )); then
  run_tb vl_quick12 $OUT/vl_hub12/tb $OUT/vec_quick
  run_tb vl_quick8 $OUT/vl_hub8/tb $OUT/vec_quick
else
  V=$OUT/vec_full
  run_tb vl_main $OUT/vl_hub12/tb $V
  run_tb vl_serial $OUT/vl_hub12/tb $V +SERIAL=1 +NODIRECTED=1
  run_tb vl_lat4 $OUT/vl_hub12/tb $V +LAT=4 +NODIRECTED=1
  run_tb vl_lat8 $OUT/vl_hub12/tb $V +LAT=8 +NODIRECTED=1
  run_tb vl_lat16 $OUT/vl_hub12/tb $V +LAT=16 +NODIRECTED=1
  run_tb vl_stall30 $OUT/vl_hub12/tb $V +LAT=4 +STALL=30 +RQSTALL=30 +CDELAY=300 +DDELAY=6 +NODIRECTED=1
  run_tb vl_stall10 $OUT/vl_hub12/tb $V +LAT=12 +STALL=10 +CDELAY=50 +DDELAY=3 +NODIRECTED=1
  run_tb vl_cdelay $OUT/vl_hub12/tb $V +CDELAY=1000 +NODIRECTED=1
  run_tb vl_slots8 $OUT/vl_hub8/tb $V
  run_tb vl_maxw17 $OUT/vl_hub17/tb $OUT/vec_w34
  run_tb vl_nosweep $OUT/vl_hubns/tb $V +NJOBS=400 +NODIRECTED=1
fi
if (( DO_ICARUS )); then
  # the same short vector set on both simulators must give identical functional counters and timing statistics
  run_tb ic_short $OUT/ic_hub12.vvp $OUT/vec_ic
  run_tb vl_short $OUT/vl_hub12/tb $OUT/vec_ic
  # counters of the vector jobs only (the beat/request totals also count the race-sensitive directed fault tests)
  cmpkeys() { grep -E "loads verified|T_load max|CLASS " $1 | sed -e 's/^TB_P10_SOURCE_LOADER: //' -e 's/, hub beats.*//' | tr -s ' '; }
  a=$(cmpkeys $OUT/logs/05_ic_short.log)
  b=$(cmpkeys $OUT/logs/05_vl_short.log)
  if [[ -n $a && $a == $b ]]; then say "SIM-EQUIV: Icarus == Verilator on the short set ($(print -r -- $a | grep -E 'loads verified'))"
  else fail "SIM-EQUIV: FAIL Icarus and Verilator statistics differ (diff of $OUT/logs/05_ic_short.log and $OUT/logs/05_vl_short.log)"; fi
fi

# ---------------------------------------------------------------- 6 flow (canonical conv flow with the real loader)
if (( DO_FLOW )); then
  step "6 canonical flow with the real loader (Icarus)"
  FD=$OUT/flow; mkdir -p $FD
  iverilog -g2012 -Wno-timescale -s tb_eits_p10_source_loader_flow -o $FD/flow.vvp $TBF $RTL $FLOWF > $OUT/logs/04_build_flow.log 2>&1 \
    && iverilog -g2012 -Wno-timescale -DPREFETCH -s tb_eits_p10_source_loader_flow -o $FD/flow_pf.vvp $TBF $RTL $FLOWF >> $OUT/logs/04_build_flow.log 2>&1 \
    && iverilog -g2012 -Wno-timescale -DPREFETCH -Ptb_eits_p10_source_loader_flow.SLOTS=8 -Ptb_eits_p10_source_loader_flow.INIT_SWEEP=1 -s tb_eits_p10_source_loader_flow -o $FD/flow_pf8s.vvp $TBF $RTL $FLOWF >> $OUT/logs/04_build_flow.log 2>&1 \
    || { fail "BUILD flow: FAIL (see $OUT/logs/04_build_flow.log)"; DO_FLOW=0; }
fi
if (( DO_FLOW )); then
  # fast second simulator for the same benches (Verilator), used as a cross-check of the Icarus verdicts
  VLFLOW=1
  vl_build flowv tb_eits_p10_source_loader_flow -- $TBF $RTL $FLOWF \
    && vl_build flowv_pf tb_eits_p10_source_loader_flow -DPREFETCH -- $TBF $RTL $FLOWF || VLFLOW=0
  ncase=0 npass=0
  for c in $(python3 -B $TOOLS/source_loader_flow_gen.py --repo-root $ROOT --list); do
    python3 -B $TOOLS/source_loader_flow_gen.py --repo-root $ROOT $c $FD/case_$c > $FD/gen_$c.log 2>&1 || { fail "FLOW $c: generator FAIL (see $FD/gen_$c.log)"; continue; }
    variants=(flow flow_pf)
    [[ $c == dw_s2 || $c == stem || $c == dense_s1_w24 ]] && variants+=(flow_pf8s)
    for v in $variants; do
      ncase=$((ncase+1))
      ( vvp -n $FD/$v.vvp +VECDIR=$FD/case_$c ) > $FD/run_${v}_$c.log 2>&1
      rc=$?
      verdict=$(grep -E "^TB_P10_SOURCE_LOADER_FLOW: (PASS|FAIL)" $FD/run_${v}_$c.log | tail -1)
      if (( rc == 0 )) && [[ $verdict == *PASS* ]]; then npass=$((npass+1)); say "FLOW $c [$v]: $verdict $(grep -E 'FLOW: loads=' $FD/run_${v}_$c.log | tail -1)"
      else fail "FLOW $c [$v]: FAIL rc=$rc ${verdict:-no verdict} (see $FD/run_${v}_$c.log)"; fi
      if (( VLFLOW )) && [[ $v != flow_pf8s ]]; then
        ( $OUT/vl_flowv${v#flow}/tb +VECDIR=$FD/case_$c ) > $FD/run_vl_${v}_$c.log 2>&1
        vrc=$?
        vverdict=$(grep -E "^TB_P10_SOURCE_LOADER_FLOW: (PASS|FAIL)" $FD/run_vl_${v}_$c.log | tail -1)
        if (( vrc == 0 )) && [[ $vverdict == *PASS* && $vverdict == $verdict && "$(grep -E 'FLOW: loads=' $FD/run_vl_${v}_$c.log | tail -1)" == "$(grep -E 'FLOW: loads=' $FD/run_${v}_$c.log | tail -1)" ]]; then
          say "FLOW $c [$v] Verilator: same verdict and loads/T_load line as Icarus"
        else fail "FLOW $c [$v] Verilator: FAIL rc=$vrc ${vverdict:-no verdict} (see $FD/run_vl_${v}_$c.log)"; fi
      fi
    done
  done
  say "FLOW: $npass/$ncase Icarus runs PASS"
fi

# ---------------------------------------------------------------- 7 lint
if (( DO_LINT )); then
  step "7 verilator -Wall --lint-only"
  for cfg in "" "-GSLOTS=8" "-GMAXW=17" "-GINIT_SWEEP=0" "-GSLOTS=8 -GMAXW=17 -GINIT_SWEEP=0"; do
    verilator --lint-only -Wall -Wno-TIMESCALEMOD ${=cfg} --top-module eits_p10_source_loader $RTL > $OUT/logs/07_lint.log 2>&1
    nw=$(grep -c "^%Warning\|^%Error" $OUT/logs/07_lint.log)
    say "LINT [${cfg:-default}]: $nw warnings/errors"
    (( nw == 0 )) || { RC=1; cp $OUT/logs/07_lint.log $OUT/logs/07_lint_bad.log; }
  done
fi

# ---------------------------------------------------------------- 8 yosys
if (( DO_YOSYS )) && (( $+commands[yosys] )); then
  step "8 yosys synth_gowin estimate (planning numbers, GowinSynthesis is run by the coordinator)"
  # yosys -p splits its script at blanks: reach the sources through a link below $OUT (no blanks in the path)
  ln -sfn $P10 $OUT/p10_link
  RTLY="$OUT/p10_link/eits_p10_source_loader.v $OUT/p10_link/eits_p10_source_loader_slot.v"
  ysum() { python3 -B - $1 <<'PY'
import re, sys
txt = open(sys.argv[1]).read()
cells = {}
for line in txt.splitlines():
    m = re.match(r'^\s+(\d+)\s+(\S+)\s*$', line)
    if m:
        cells[m.group(2)] = cells.get(m.group(2), 0) + int(m.group(1))
lut = sum(v for k, v in cells.items() if k.startswith('LUT'))
ff = sum(v for k, v in cells.items() if k.startswith('DFF'))
mux = sum(v for k, v in cells.items() if k.startswith('MUX2'))
print('LUT %d ALU %d FF %d MUX2_LUTx %d RAM16SDP4 %d DSP(MULT) %d' % (lut, cells.get('ALU', 0), ff, mux,
      cells.get('RAM16SDP4', 0), cells.get('MULT18X18', 0) + cells.get('MULT9X9', 0)))
PY
  }
  for cfg in "12 20 1" "8 20 1" "12 17 1" "8 17 0" "12 20 0"; do
    set -- ${=cfg}; sl=$1; mw=$2; sw=$3
    for mode in "lutram:" "nolutram:-nolutram"; do
      tag=${mode%%:*}; opt=${mode#*:}
      ylog=$OUT/logs/08_yosys_${sl}_${mw}_${sw}_${tag}
      rm -f $ylog.stat
      yosys -q -p "read_verilog -sv $RTLY; chparam -set SLOTS $sl -set MAXW $mw -set INIT_SWEEP $sw eits_p10_source_loader; synth_gowin -top eits_p10_source_loader -noiopads -nobram $opt; tee -o $ylog.stat stat" > $ylog.log 2>&1
      res=$(ysum $ylog.stat 2>&1)
      if [[ -s $ylog.stat && $res == LUT* ]]; then say "YOSYS SLOTS=$sl MAXW=$mw INIT_SWEEP=$sw $tag: $res"
      else fail "YOSYS SLOTS=$sl MAXW=$mw INIT_SWEEP=$sw $tag: FAIL (see $ylog.log)"; fi
    done
  done
  rm -f $OUT/logs/08_net.json
  yosys -q -p "read_verilog -sv $RTLY; synth_gowin -top eits_p10_source_loader -noiopads -nobram -json $OUT/logs/08_net.json" > $OUT/logs/08_net.log 2>&1
  python3 -B $TOOLS/source_loader_depth.py $OUT/logs/08_net.json --top 3 > $OUT/logs/08_depth.log 2>&1
  if (( $? == 0 )); then say "DEPTH (planning): $(sed -n 2p $OUT/logs/08_depth.log | cut -c1-96)"; else fail "DEPTH: FAIL (see $OUT/logs/08_depth.log)"; fi
elif (( DO_YOSYS )); then say "YOSYS: BLOCKED yosys not found"; fi

# ---------------------------------------------------------------- 9 mutants
if (( DO_MUT )); then
  step "9 mutation check"
  python3 -B $TOOLS/source_loader_mutants.py --repo-root $ROOT --vecdir $OUT/vec_full --work $OUT/mutants > $OUT/logs/09_mutants.log 2>&1
  if (( $? == 0 )); then say "$(tail -1 $OUT/logs/09_mutants.log)"; else fail "MUTANTS: $(tail -1 $OUT/logs/09_mutants.log)"; fi
fi

step "result"
if (( RC == 0 )); then say "SOURCE_LOADER_TB: PASS"; else say "SOURCE_LOADER_TB: FAIL"; fi
exit $RC
