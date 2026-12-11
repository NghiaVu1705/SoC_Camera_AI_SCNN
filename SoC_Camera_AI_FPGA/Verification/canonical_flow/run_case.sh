#!/bin/zsh
# Canonical conv-flow harness: generate, build and run ONE case (Verification plan VC-01b).
# The canonical modules (conv_parent_adapter, conv_tile_controller, source_hub, weight_bank,
# shared_numeric_domain) are instantiated unmodified in tb_flow.v; BSRAM is the vendor model.
#
# usage: run_case.sh <RUNDIR> <case> [iverilog defines, e.g. -DPREFETCH -DSHORT_WD ...]
#   <case>  a synthetic layer of gen_case.py, or an r_* case of gen_real.py (shipped weights)
#   -DSHORT_WD limits the TB watchdog to 30000 cycles (run_canonical_flow.sh always passes it; without
#   it a hung run needs 40 million cycles to time out)
#   env: EITS_FPGA_ROOT  package SoC_Camera_AI_FPGA (default: two levels above this file)
#        GOWIN           GowinIDE directory (default /Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE)
#        PRIM            vendor GW5A primitives (default $GOWIN/simlib/gw5a/prim_sim.v); its SHA-256
#                        must equal pins/prim_sim.sha256 or the case is BLOCKED
#        EITS_PINS       directory with prim_sim.sha256 (default ../pins)
#        TAG             suffix of the .vvp and log names inside RUNDIR (default "default")
#        MODEL=p10       build with src/rtl_p10/sim/DPB.v + gsr_stub.v instead of the vendor model
#                        (that model ignores the write byte-enables: SPLIT=1 shows the damage)
#        SPLIT=1         byte-lane source load beats (read by gen_case.py)
# stdout: the verdict line of the TB ('FLOW: PASS checks=N errors=0' / 'FLOW: FAIL ...'), or one
#         line naming why there is none. Exit status:
#   0 verdict PASS (vvp rc 0)   1 verdict FAIL (vvp rc != 0, the TB ends every FAIL in $fatal)
#   2 generator failed   3 compile failed   4 BLOCKED (tool/model missing, vendor model SHA mismatch)
#   5 no verdict, or a verdict that disagrees with the vvp exit status   64 usage
set -u
HERE=${0:A:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
RTL="$ROOT/src/rtl_canonical"
PINS=${EITS_PINS:-${HERE:h}/pins}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PRIM=${PRIM:-$GOWIN/simlib/gw5a/prim_sim.v}
(( $# >= 2 )) || { print -u2 "usage: $0 <RUNDIR> <case> [iverilog defines...]"; exit 64; }
OUT=$1; CASE=$2; shift 2
TAG=${TAG:-default}

for t in iverilog vvp python3 shasum; do
  (( $+commands[$t] )) || { echo "BLOCKED: $t not found in PATH"; exit 4; }
done
RTL_FILES=(eits_conv_parent_adapter eits_conv_tile_controller eits_source_hub eits_source_pool
  eits_source_vector_reader eits_stem_row_formatter eits_dw_row_formatter eits_ocr_chunk_formatter
  eits_weight_bank eits_weight_bank_core_guarded eits_shared_numeric_domain eits_compute_array
  eits_mac_pe eits_dot16 eits_requant_lane eits_rq_transaction_shim)
SRCS=()
for m in $RTL_FILES; do
  [[ -r $RTL/$m.v ]] || { echo "BLOCKED: canonical RTL file $RTL/$m.v missing"; exit 4; }
  SRCS+=("$RTL/$m.v")
done
if [[ ${MODEL:-vendor} == p10 ]]; then
  DPB="$ROOT/src/rtl_p10/sim/DPB.v"
  [[ -r $DPB ]] || { echo "BLOCKED: missing memory model $DPB"; exit 4; }
  MEM=("$HERE/gsr_stub.v" "$DPB")
else
  [[ -r $PRIM ]] || { echo "BLOCKED: missing vendor model $PRIM"; exit 4; }
  [[ -r $PINS/prim_sim.sha256 ]] || { echo "BLOCKED: missing pin $PINS/prim_sim.sha256"; exit 4; }
  got=$(shasum -a 256 "$PRIM" | cut -c1-64); want=$(cut -c1-64 "$PINS/prim_sim.sha256")
  [[ $got == $want ]] || { echo "BLOCKED: vendor model SHA-256 mismatch (got $got, pinned $want)"; exit 4; }
  MEM=("$PRIM")
fi

mkdir -p "$OUT"
export EITS_FPGA_ROOT="$ROOT"
if [[ $CASE == r_* ]]; then GEN=gen_real.py; else GEN=gen_case.py; fi
python3 -B "$HERE/$GEN" "$CASE" "$OUT" > "$OUT/gen_$TAG.log" 2>&1 \
  || { echo "GEN FAIL (see $OUT/gen_$TAG.log)"; tail -5 "$OUT/gen_$TAG.log" >&2; exit 2; }
iverilog -g2012 -Wno-timescale -s tb_flow "$@" -o "$OUT/tb_$TAG.vvp" "$HERE/tb_flow.v" "${SRCS[@]}" \
  "${MEM[@]}" > "$OUT/compile_$TAG.log" 2>&1 \
  || { echo "COMPILE FAIL (see $OUT/compile_$TAG.log)"; tail -5 "$OUT/compile_$TAG.log" >&2; exit 3; }
( cd "$OUT" && vvp -n "tb_$TAG.vvp" ) > "$OUT/run_$TAG.log" 2>&1
rc_vvp=$?

# exactly one verdict line must exist and it must be the last FLOW line; the TB ends a PASS with
# $finish (vvp rc 0) and every FAIL with $fatal (vvp rc != 0): any other combination is not a verdict
nverdict=$(grep -cE "^FLOW: (PASS|FAIL)" "$OUT/run_$TAG.log")
line=$(grep -E "^FLOW:" "$OUT/run_$TAG.log" | tail -1)
if (( nverdict != 1 )) || [[ ! $line =~ '^FLOW: (PASS|FAIL)' ]]; then
  echo "NO VERDICT (verdict lines: $nverdict, last FLOW line: ${line:-none}, vvp rc=$rc_vvp, see $OUT/run_$TAG.log)"; exit 5
fi
if [[ $line == "FLOW: PASS "* ]]; then
  (( rc_vvp == 0 )) || { echo "NO VERDICT (PASS line but vvp rc=$rc_vvp, see $OUT/run_$TAG.log)"; exit 5; }
  print -r -- "$line"; exit 0
fi
(( rc_vvp != 0 )) || { echo "NO VERDICT (FAIL line but vvp rc=0, see $OUT/run_$TAG.log)"; exit 5; }
print -r -- "$line"
exit 1
