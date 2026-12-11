#!/bin/zsh
# run_ddr_mux_tb.sh - verification runner of eits_p10_ddr_mux and eits_p10_dp_reset (Phase 12 work package WP4).
#
# usage: run_ddr_mux_tb.sh [-j N] [--nbeats N] [--iv-beats N] <OUTDIR> [step ...]
#   steps (default: lint dp iv vl variants area cones):
#     lint      Verilator -Wall --lint-only of both modules (default parameters and parameter variants) + Yosys check
#     dp        tb_eits_p10_dp_reset with Icarus, STRETCH = 8 (contract) and the variants 1 2 3 12
#     iv        tb_eits_p10_ddr_mux with Icarus, +NBEATS=<iv-beats> (default 20000; the full 1,000,000 take ~10 minutes)
#     vl        tb_eits_p10_ddr_mux built with Verilator (--binary --timing), +NBEATS=<nbeats> (default 1000000)
#     xcheck    same short run (+NBEATS=<iv-beats>) on Icarus and Verilator: the PASS lines (check counts) must be identical
#     variants  parameter variants of the ddr_mux TB (R0_FIFO_DEPTH 0/2/4/8/32, caps, TAG_DEPTH, WR_CAP, MAX_BEATS) with Verilator
#     mutants   negative controls (tools/ddr_mux_mutants.py, 72 mutants of the RTL): the TB must FAIL on every mutant
#     mutants_retry  re-run the mutants of an earlier run that were not KILLED (interrupted builds, survivors)
#     area      Yosys planning estimate (tools/ddr_mux_area.py)
#     cones     structural check that the ready paths are short functions of registers (tools/ddr_mux_cones.py)
#     dpmutants 8 negative controls of eits_p10_dp_reset (Icarus)
#   -j N        parallel jobs for builds / mutants / variants (default 2: the machine is shared)
# Everything is written below OUTDIR (it must be outside the package).  Each run prints its verdict line and the
# script exits non-zero when any step fails.  The TBs print "TB_P10_DDRMUX: PASS checks=N errors=0" and
# "TB_P10_DPRESET: PASS checks=N errors=0".
set -u
SELF=${0:a}                               # absolute path, symlinks kept (use the /tmp alias of the package)
HERE=${SELF:h}
RTL=${HERE:h}                             # src/rtl_p10
PKG=${RTL:h:h:h}                          # package root (FPGA tree and Documents)
NBEATS=1000000
IVBEATS=20000
JOBS=2
OUT=""
typeset -a STEPS
STEPS=()
while (( $# )); do
  case $1 in
    -j) JOBS=$2; shift 2 ;;
    --nbeats) NBEATS=$2; shift 2 ;;
    --iv-beats) IVBEATS=$2; shift 2 ;;
    --one-mutant) shift; MODE=one-mutant; break ;;
    --one-variant) shift; MODE=one-variant; break ;;
    -h|--help) sed -n '2,/^set -u/p' $SELF | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) if [[ -z $OUT ]]; then OUT=$1; else STEPS+=($1); fi; shift ;;
  esac
done
DUT=$RTL/eits_p10_ddr_mux.v
DPR=$RTL/eits_p10_dp_reset.v
TB=$RTL/tb/tb_eits_p10_ddr_mux.v
TBDP=$RTL/tb/tb_eits_p10_dp_reset.v
VFLAGS=(--binary --timing -j 1 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-MULTIDRIVEN -Wno-BLKANDNBLK -Wno-INITIALDLY -O1 -CFLAGS -O1)

# ---------------------------------------------------------------------- helpers
# vbuild <dir> <dut-file> [verilator -G options...]  -> <dir>/tbv
vbuild() {
  local d=$1 dut=$2; shift 2
  rm -rf $d
  verilator $VFLAGS --top-module tb_eits_p10_ddr_mux --Mdir $d -o tbv "$@" $TB $dut > $d.build.log 2>&1
  [[ -x $d/tbv ]]
}
# run a verilated TB: vrun <dir> <tag> [plusargs...] -> prints the verdict line, returns 0 on PASS
vrun() {
  local d=$1 tag=$2; shift 2
  timeout 3000 $d/tbv "$@" > $d.$tag.log 2>&1
  local rc=$?
  local line=$(grep -E "TB_P10_DDRMUX: (PASS|FAIL)" $d.$tag.log | tail -1)
  print -r -- "$tag: rc=$rc ${line:-NO_VERDICT}"
  [[ $rc -eq 0 && $line == *PASS* ]]
}

if [[ ${MODE:-} == one-mutant ]]; then
  # internal: <outdir> <mutant-file>
  O=$1; f=$2; n=${f:t:r}
  ok=0
  for try in 1 2 3; do                      # a build killed from outside (shared machine) is retried
    vbuild $O/$n $f && { ok=1; break; }
    grep -q "error:" $O/$n.build.log && break     # a real compiler / Verilator error is not retried
    sleep 3
  done
  (( ok )) || { print -r -- "$n BUILD_FAIL"; exit 0; }
  timeout 1200 $O/$n/tbv +NBEATS=3000 +MAXERR=1 > $O/$n.run.log 2>&1
  rc=$?
  v=$(grep -E "TB_P10_DDRMUX: (PASS|FAIL)" $O/$n.run.log | tail -1 | cut -c1-90)
  f1=$(grep -m1 "^FAIL:" $O/$n.run.log | cut -c1-90)
  if [[ $rc -ne 0 && $v == *FAIL* ]]; then print -r -- "$n KILLED   $f1"; else print -r -- "$n SURVIVED rc=$rc $v"; fi
  rm -rf $O/$n
  exit 0
fi
if [[ ${MODE:-} == one-variant ]]; then
  # internal: <outdir> <name> <-G options...>
  O=$1; name=$2; shift 2
  if vbuild $O/v_$name $DUT "$@"; then
    vrun $O/v_$name $name +NBEATS=30000 || print -r -- "$name FAILED"
  else
    print -r -- "$name: BUILD_FAIL (see $O/v_$name.build.log)"
  fi
  exit 0
fi

if [[ -z $OUT ]]; then print -u2 "run_ddr_mux_tb: <OUTDIR> is required"; exit 2; fi
case ${OUT:A} in ${PKG:A}/*|${PKG:A}) print -u2 "run_ddr_mux_tb: OUTDIR must be outside the package"; exit 2 ;; esac
mkdir -p $OUT || exit 2
(( ${#STEPS} )) || STEPS=(lint dp iv vl variants area cones)
export PYTHONDONTWRITEBYTECODE=1
rc_all=0
note() { print -r -- "$*" | tee -a $OUT/summary.txt; }
: > $OUT/summary.txt

for step in $STEPS; do
  case $step in
  lint)
    note "== lint"
    for mod in eits_p10_ddr_mux eits_p10_dp_reset; do
      n=$(verilator --lint-only -Wall -Wno-DECLFILENAME --top-module $mod $RTL/$mod.v 2>&1 | grep -c "%Warning\|%Error")
      note "lint $mod (default parameters): $n warnings/errors"
      [[ $n -eq 0 ]] || rc_all=1
    done
    for g in "-GR0_FIFO_DEPTH=0" "-GR0_FIFO_DEPTH=2" "-GR0_FIFO_DEPTH=32 -GTAG_DEPTH=24" "-GMAX_BEATS=1 -GWR_CAP=1" "-GMAX_BEATS=255 -GCAP2=60 -GTAG_DEPTH=63" "-GCHECK_PROTO=0"; do
      n=$(verilator --lint-only -Wall -Wno-DECLFILENAME ${=g} --top-module eits_p10_ddr_mux $DUT 2>&1 | grep -c "%Warning\|%Error")
      note "lint eits_p10_ddr_mux ($g): $n warnings/errors"
      [[ $n -eq 0 ]] || rc_all=1
    done
    for s in 1 2 3 8 12 15; do
      n=$(verilator --lint-only -Wall -Wno-DECLFILENAME -GSTRETCH=$s --top-module eits_p10_dp_reset $DPR 2>&1 | grep -c "%Warning\|%Error")
      note "lint eits_p10_dp_reset (STRETCH=$s): $n warnings/errors"
      [[ $n -eq 0 ]] || rc_all=1
    done
    yrc=0
    for mod in eits_p10_ddr_mux eits_p10_dp_reset; do
      yosys -q -p "read_verilog -sv \"$RTL/$mod.v\"; hierarchy -check -top $mod; proc; check -assert" > $OUT/yosys_check_$mod.log 2>&1 || yrc=1
    done
    note "yosys hierarchy -check / proc / check -assert (both modules): rc=$yrc"
    [[ $yrc -eq 0 ]] || rc_all=1
    ;;
  dp)
    note "== dp_reset"
    for s in 8 1 2 3 12; do
      iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_dp_reset -P tb_eits_p10_dp_reset.STRETCH=$s -o $OUT/dp_$s.vvp $TBDP $DPR > $OUT/dp_$s.compile.log 2>&1 || { note "dp STRETCH=$s COMPILE_FAIL"; rc_all=1; continue; }
      (cd $OUT && vvp -n dp_$s.vvp > dp_$s.run.log 2>&1)
      rcs=$?
      line=$(grep -E "TB_P10_DPRESET: (PASS|FAIL)" $OUT/dp_$s.run.log | tail -1)
      note "dp STRETCH=$s: rc=$rcs ${line:-NO_VERDICT}"
      [[ $rcs -eq 0 && $line == *PASS* ]] || rc_all=1
    done
    ;;
  iv)
    note "== ddr_mux, Icarus, +NBEATS=$IVBEATS"
    iverilog -g2012 -Wall -Wno-timescale -s tb_eits_p10_ddr_mux -o $OUT/mux_iv.vvp $TB $DUT > $OUT/mux_iv.compile.log 2>&1 || { note "iv COMPILE_FAIL"; rc_all=1; continue; }
    (cd $OUT && vvp -n mux_iv.vvp +NBEATS=$IVBEATS > mux_iv.run.log 2>&1)
    rcs=$?
    line=$(grep -E "TB_P10_DDRMUX: (PASS|FAIL)" $OUT/mux_iv.run.log | tail -1)
    note "iv: rc=$rcs ${line:-NO_VERDICT}"
    [[ $rcs -eq 0 && $line == *PASS* ]] || rc_all=1
    ;;
  vl)
    note "== ddr_mux, Verilator, +NBEATS=$NBEATS"
    if vbuild $OUT/vl $DUT; then
      r=$(vrun $OUT/vl full +NBEATS=$NBEATS); rcs=$?
      note "vl: $r"
      grep -E "TB_P10_DDRMUX: (T[0-9]|totals|grants)" $OUT/vl.full.log | while read -r l; do note "   $l"; done
      [[ $rcs -eq 0 ]] || rc_all=1
    else
      note "vl BUILD_FAIL (see $OUT/vl.build.log)"; rc_all=1
    fi
    ;;
  xcheck)
    note "== Icarus / Verilator cross check, +NBEATS=$IVBEATS"
    iverilog -g2012 -Wno-timescale -s tb_eits_p10_ddr_mux -o $OUT/x_iv.vvp $TB $DUT > $OUT/x_iv.compile.log 2>&1 || { note "xcheck Icarus COMPILE_FAIL"; rc_all=1; continue; }
    (cd $OUT && vvp -n x_iv.vvp +NBEATS=$IVBEATS > x_iv.run.log 2>&1)
    vbuild $OUT/x_vl $DUT || { note "xcheck Verilator BUILD_FAIL"; rc_all=1; continue; }
    $OUT/x_vl/tbv +NBEATS=$IVBEATS > $OUT/x_vl.run.log 2>&1
    a=$(grep "^TB_P10_DDRMUX:" $OUT/x_iv.run.log); b=$(grep "^TB_P10_DDRMUX:" $OUT/x_vl.run.log)
    if [[ $a == $b && $a == *PASS* ]]; then note "xcheck: IDENTICAL ($(print -r -- $a | tail -1))"; else note "xcheck: DIFFERENT or FAIL"; rc_all=1; fi
    ;;
  variants)
    note "== parameter variants (Verilator, +NBEATS=30000, $JOBS jobs)"
    {
      print -r -- "r0d0 -GR0_FIFO_DEPTH=0"
      print -r -- "r0d2 -GR0_FIFO_DEPTH=2"
      print -r -- "r0d4 -GR0_FIFO_DEPTH=4"
      print -r -- "r0d8 -GR0_FIFO_DEPTH=8"
      print -r -- "r0d32 -GR0_FIFO_DEPTH=32"
      print -r -- "tag8 -GTAG_DEPTH=8"
      print -r -- "tag24 -GTAG_DEPTH=24"
      print -r -- "caps -GCAP0=2 -GCAP1=3 -GCAP2=5 -GCAP3=1 -GCAP4=12"
      print -r -- "wrcap4 -GWR_CAP=4"
      print -r -- "wrcap1 -GWR_CAP=1"
      print -r -- "beats4 -GMAX_BEATS=4"
      print -r -- "beats31 -GMAX_BEATS=31"
    } > $OUT/variants.list
    # the TB parameters follow the DUT parameters through the same -G names
    < $OUT/variants.list xargs -P $JOBS -L 1 zsh -c 'n=$0; exec zsh '"$SELF"' --one-variant '"$OUT"' $n "$@"' > $OUT/variants.result 2>&1
    grep -E "PASS|FAIL|BUILD" $OUT/variants.result | while read -r l; do note "   $l"; done
    nf=$(grep -c -E "FAIL|BUILD_FAIL|NO_VERDICT" $OUT/variants.result)
    [[ $nf -eq 0 ]] || rc_all=1
    ;;
  mutants)
    note "== mutants (Verilator, +NBEATS=3000 +MAXERR=1, $JOBS jobs)"
    rm -rf $OUT/mut; mkdir -p $OUT/mut
    python3 -B $HERE/ddr_mux_mutants.py --src $DUT --out $OUT/mut > $OUT/mut/gen.log 2>&1 || { note "mutant generation FAILED"; rc_all=1; continue; }
    ls $OUT/mut/m*.v | xargs -P $JOBS -I{} zsh $SELF --one-mutant $OUT/mut {} > $OUT/mut/results.unsorted 2>&1
    sort $OUT/mut/results.unsorted > $OUT/mut/results.txt
    nk=$(grep -c KILLED $OUT/mut/results.txt); ns=$(grep -c "SURVIVED\|BUILD_FAIL" $OUT/mut/results.txt)
    note "mutants: $nk killed, $ns survived or failed to build (list: $OUT/mut/results.txt)"
    grep -E "SURVIVED|BUILD_FAIL" $OUT/mut/results.txt | while read -r l; do note "   $l"; done
    [[ $ns -eq 0 ]] || rc_all=1
    ;;
  mutants_retry)
    note "== mutants: re-run of the mutants of a previous run that were not KILLED (build interrupted or survivors)"
    [[ -f $OUT/mut/results.txt ]] || { note "no previous results in $OUT/mut"; rc_all=1; continue; }
    grep -v KILLED $OUT/mut/results.txt | awk '{print $1}' > $OUT/mut/retry.list
    grep KILLED $OUT/mut/results.txt > $OUT/mut/results.keep
    : > $OUT/mut/results.retry
    while read -r n; do print -r -- $OUT/mut/$n.v; done < $OUT/mut/retry.list | xargs -P $JOBS -I{} zsh $SELF --one-mutant $OUT/mut {} >> $OUT/mut/results.retry 2>&1
    cat $OUT/mut/results.keep $OUT/mut/results.retry | sort > $OUT/mut/results.txt
    nk=$(grep -c KILLED $OUT/mut/results.txt); ns=$(grep -c "SURVIVED\|BUILD_FAIL" $OUT/mut/results.txt)
    note "mutants after the retry: $nk killed, $ns survived or failed to build (list: $OUT/mut/results.txt)"
    grep -E "SURVIVED|BUILD_FAIL" $OUT/mut/results.txt | while read -r l; do note "   $l"; done
    [[ $ns -eq 0 ]] || rc_all=1
    ;;
  area)
    note "== area (Yosys planning estimate)"
    python3 -B $HERE/ddr_mux_area.py --rtl $RTL --out $OUT/area > $OUT/area.txt 2>&1
    arc=$?
    while read -r l; do note "   $l"; done < $OUT/area.txt
    [[ $arc -eq 0 ]] || rc_all=1
    ;;
  cones)
    note "== cones (structural)"
    python3 -B $HERE/ddr_mux_cones.py --rtl $DUT --out $OUT/cones > $OUT/cones.txt 2>&1
    crc=$?
    tail -1 $OUT/cones.txt | while read -r l; do note "   $l"; done
    [[ $crc -eq 0 ]] || rc_all=1
    ;;
  dpmutants)
    note "== dp_reset mutants (Icarus)"
    rm -rf $OUT/dpmut; mkdir -p $OUT/dpmut
    python3 -B $HERE/ddr_mux_mutants.py --which dp --src $DPR --out $OUT/dpmut > $OUT/dpmut/gen.log 2>&1 || { note "dp mutant generation FAILED"; rc_all=1; continue; }
    ndp=0; nds=0
    for f in $OUT/dpmut/m*.v; do
      n=${f:t:r}
      iverilog -g2012 -Wno-timescale -s tb_eits_p10_dp_reset -P tb_eits_p10_dp_reset.NRAND=20000 -o $OUT/dpmut/$n.vvp $TBDP $f > $OUT/dpmut/$n.compile.log 2>&1 || { note "   $n COMPILE_FAIL"; nds=$((nds+1)); continue; }
      (cd $OUT/dpmut && vvp -n $n.vvp > $n.run.log 2>&1); r=$?
      if [[ $r -ne 0 ]] && grep -q "TB_P10_DPRESET: FAIL" $OUT/dpmut/$n.run.log; then ndp=$((ndp+1)); else nds=$((nds+1)); note "   $n SURVIVED"; fi
    done
    note "dp_reset mutants: $ndp killed, $nds survived"
    [[ $nds -eq 0 ]] || rc_all=1
    ;;
  *) print -u2 "unknown step $step"; rc_all=2 ;;
  esac
done
note "run_ddr_mux_tb: exit $rc_all"
exit $rc_all
