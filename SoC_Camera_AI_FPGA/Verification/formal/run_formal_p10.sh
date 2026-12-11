#!/bin/zsh
# VD-06: Formal SVA verification runner via Yosys + yosys-smtbmc -s z3 (BMC + temporal induction).
set -u
HERE=${0:A:h}
PKG=${HERE:h:h}
SRC="$PKG/src/rtl_p10"
OUT=${1:-$(mktemp -d /tmp/eits_vd06_formal.XXXXXX)}
[[ -n $OUT ]] || exit 2
OUT=${OUT:A}
mkdir -p "$OUT" || exit 2
if [[ -n $(ls -A "$OUT") ]]; then
  echo "VD06_FORMAL: output directory must be empty: $OUT" >&2
  exit 2
fi

for tool in yosys yosys-smtbmc z3; do
  command -v "$tool" >/dev/null 2>&1 || { echo "VD06_FORMAL: BLOCKED $tool missing"; exit 4; }
done

pass=0
fail=0

prep_smt2() {
  local wd=$1 top=$2 extra=$3
  mkdir -p "$wd"
  cat > "$wd/prep.ys" <<EOF
read_verilog -formal -sv $extra
hierarchy -check -top $top
proc
flatten
async2sync
chformal -assert -early
opt -fast
dffunmap
write_smt2 -wires model.smt2
EOF
  ( cd "$wd" && yosys -q -l yosys.log prep.ys )
}

run_proof() {
  local name=$1 top=$2 extra=$3 depth=$4
  local wd="$OUT/$name"
  prep_smt2 "$wd" "$top" "$extra"
  if (( $? != 0 )); then
    echo "FORMAL $name: FAIL yosys prep (see $wd/yosys.log)"
    fail=$((fail + 1))
    return
  fi
  yosys-smtbmc -s z3 -t "$depth" "$wd/model.smt2" > "$wd/bmc.log" 2>&1
  local rc_bmc=$?
  yosys-smtbmc -s z3 -i -t "$depth" "$wd/model.smt2" > "$wd/ind.log" 2>&1
  local rc_ind=$?
  if (( rc_bmc == 0 && rc_ind == 0 )); then
    echo "FORMAL $name: PASS (BMC d=$depth rc=0, IND d=$depth rc=0)"
    pass=$((pass + 1))
  else
    echo "FORMAL $name: FAIL (bmc_rc=$rc_bmc ind_rc=$rc_ind, logs $wd/{bmc,ind}.log)"
    fail=$((fail + 1))
  fi
}

run_proof_sb() {
  local name=$1 top=$2 extra=$3 depth=$4
  run_proof "$name" "$top" "$extra" "$depth"
  local wd_sb="$OUT/${name}_sb"
  prep_smt2 "$wd_sb" "$top" "-DFORMAL_SCOREBOARD $extra"
  if (( $? != 0 )); then
    echo "FORMAL ${name}_sb: FAIL yosys prep"
    fail=$((fail + 1))
    return
  fi
  yosys-smtbmc -s z3 -t "$depth" "$wd_sb/model.smt2" > "$wd_sb/bmc.log" 2>&1
  if (( $? == 0 )); then
    echo "FORMAL ${name}_scoreboard: PASS (BMC d=$depth rc=0)"
    pass=$((pass + 1))
  else
    echo "FORMAL ${name}_scoreboard: FAIL (see $wd_sb/bmc.log)"
    fail=$((fail + 1))
  fi
}

run_proof "ddr_h_guard" "formal_ddr_h_guard" \
  "\"$SRC/eits_p10_ddr_h_guard.v\" \"$HERE/formal_ddr_h_guard.sv\"" 20

run_proof "dp_reset" "formal_dp_reset" \
  "\"$SRC/eits_p10_dp_reset.v\" \"$HERE/formal_dp_reset.sv\"" 20

run_proof "apb_dec" "formal_apb_dec" \
  "\"$SRC/eits_p10_apb_dec.v\" \"$HERE/formal_apb_dec.sv\"" 15

run_proof_sb "xfifo_s_style0_ff" "formal_xfifo_s" \
  "-DFORMAL_STYLE=0 \"$SRC/eits_p10_sim_prim.v\" \"$SRC/eits_p10_xfifo_s.v\" \"$HERE/formal_xfifo_s.sv\"" 10

run_proof_sb "xfifo_s_style1_bram" "formal_xfifo_s" \
  "-DFORMAL_STYLE=1 \"$SRC/eits_p10_sim_prim.v\" \"$SRC/eits_p10_xfifo_s.v\" \"$HERE/formal_xfifo_s.sv\"" 10

run_proof_sb "ddr_ctx_wstage" "formal_ddr_ctx_wstage" \
  "\"$SRC/eits_p10_ddr_wstage.v\" \"$SRC/eits_p10_ddr_ctx.v\" \"$HERE/formal_ddr_ctx_wstage.sv\"" 10

echo "VD06_FORMAL: $([[ $fail -eq 0 ]] && echo PASS || echo FAIL) proofs=$pass fail=$fail"
[[ $fail -eq 0 ]]
