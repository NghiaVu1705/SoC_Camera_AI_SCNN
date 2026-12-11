#!/bin/zsh
# Golden-fed canonical conv flow (Verification plan VC-01b, second part).
# tb_flow_gold.v drives the UNMODIFIED canonical conv_parent_adapter, conv_tile_controller, source_hub,
# weight_bank and shared_numeric_domain (vendor BSRAM model prim_sim.v) with the REAL records, weight rows
# and parameters of the 70 conv-like nodes of the P10 bundle and the REAL activations of the golden set;
# the expected values are the golden node outputs (external data, SHA-256 checked, never copied).
#
# usage: run_canonical_golden.sh [options] <OUTDIR>   regenerate everything into OUTDIR and judge it
#        run_canonical_golden.sh --selftest           judge / selection self-test, no simulation, no golden data
#   --long            every command of every node (3 939 commands, runs of <= 128 commands) instead of the
#                     default selection (all commands of small nodes, corners + middle of the others)
#   --cases c0,c1     golden cases (default case00,case01; also warm_frame1 for the coarse model)
#   --parts list      nodes,stress,variants,credit,chain,neg,xcheck,legacy (default: all but legacy)
#                       nodes     70 conv nodes x cases, real records / weights / activations
#                       stress    all 70 nodes (first golden case) under random backpressure / skew on every handshake
#                       variants  sink backpressure, source/weight skewed returns, stress, prefetch, BULK256,
#                                 alternative quiescent expression, byte-lane load beats (10 nodes each)
#                       credit    RQ credit ceiling 1..7 with the sink watermark, 4 profiles
#                       chain     multi-node chains whose intermediate tensors are the DUT output
#                       neg       golden-level negatives (wrong weight row / bias / shift / multiplier / tile origin /
#                                 source word / expected value) + the wiring negatives of the legacy matrix
#                       xcheck    short runs executed on BOTH engines: verdict, dump and coverage must be identical
#                       legacy    also run run_canonical_flow.sh (the 40-run matrix; 2 SKIP while sim/DPB.v is absent)
#   --engine e        verilator (default when installed: --binary --timing, ~60x faster) or icarus
#   --jobs N          simulations in parallel (default 2)
#   --bundle DIR      use an existing bundle (gen_p10_bundle.sh output) instead of regenerating it
#   --only a,b,c      restrict the node-based groups to these node ids (debug)
#   --timeout S       wall-clock limit of one simulation (default 7200)
#   env: EITS_FPGA_ROOT, EITS_GOLDEN, GOWIN, PRIM, EITS_PINS; CG_KEEP=1 keeps the vector and dump files
# Last line: 'CANONICAL_GOLDEN: PASS nodes=70 commands=N errors=0' rc 0; FAIL rc 1; BLOCKED rc 4.
set -u
SELF=${0:A}
HERE=${SELF:h}
ROOT=${EITS_FPGA_ROOT:-${HERE:h:h}}
PINS=${EITS_PINS:-${HERE:h}/pins}
GOWIN=${GOWIN:-/Applications/GowinIDE.app/Contents/Resources/Gowin_EDA/IDE}
PRIM=${PRIM:-$GOWIN/simlib/gw5a/prim_sim.v}
GEN="$HERE/gen_gold.py"
TB="$HERE/tb_flow_gold.v"
RTL="$ROOT/src/rtl_canonical"
RTL_FILES=(eits_conv_parent_adapter eits_conv_tile_controller eits_source_hub eits_source_pool
  eits_source_vector_reader eits_stem_row_formatter eits_dw_row_formatter eits_ocr_chunk_formatter
  eits_weight_bank eits_weight_bank_core_guarded eits_shared_numeric_domain eits_compute_array
  eits_mac_pe eits_dot16 eits_requant_lane eits_rq_transaction_shim)
export EITS_FPGA_ROOT="$ROOT" PRIM PYTHONDONTWRITEBYTECODE=1

tmo() {   # tmo <seconds> cmd...   (GNU timeout when present, else perl alarm)
  local s=$1; shift
  if (( $+commands[timeout] )); then timeout -k 20 $s "$@"; else perl -e 'alarm shift; exec @ARGV' $s "$@"; fi
}

# image of a testbench variant: tag = base | bulk256
vl_img() { print -r -- "$OUT/build/vl_$1/tb_gold_vl"; }
ic_img() { print -r -- "$OUT/build/ic_$1.vvp"; }

# ------------------------------------------------------------------ worker: one simulation + its judge
if [[ ${1:-} == --worker ]]; then
  OUT=$2; JID=$3; JT=${4:-7200}; ENGINE=${5:-verilator}
  jd="$OUT/jobs/$JID"
  row=$(grep -m1 "^$JID|" "$OUT/jobs/jobs.tsv")
  f=("${(@s:|:)row}")
  defs=$f[5]; plus=$f[6]
  tag=base; [[ -n $defs ]] && tag=${${defs//,/_}:l}
  # the wiring negatives were documented on the 4-state engine (QUIESCENT_EXPR locks at X there): they run on Icarus
  [[ $JID == wire.* ]] && ENGINE=icarus
  print $ENGINE > "$jd/engine.txt"
  s0=$SECONDS
  if [[ $ENGINE == verilator ]]; then
    ( cd "$jd" && tmo $JT "$(vl_img $tag)" +vec="$jd/vec" +dump="$jd/got.hex" ${=plus} > run.log 2>&1; echo $? > vvp.rc )
  else
    ( cd "$jd" && tmo $JT vvp -n "$(ic_img $tag)" +vec="$jd/vec" +dump="$jd/got.hex" ${=plus} > run.log 2>&1; echo $? > vvp.rc )
  fi
  print $(( SECONDS - s0 )) > "$jd/wall.txt"
  if [[ $JID == xchk.* && $ENGINE == verilator ]]; then      # the same stimulus on the other engine
    ( cd "$jd" && tmo $JT vvp -n "$(ic_img $tag)" +vec="$jd/vec" +dump="$jd/got_ic.hex" ${=plus} > run_ic.log 2>&1; echo $? > vvp_ic.rc )
  fi
  python3 -B "$GEN" judge "$jd" > "$jd/judge.txt" 2>&1
  if [[ -z ${CG_KEEP:-} ]]; then rm -f "$jd"/vec/*.hex(N) "$jd/got.hex"(N) "$jd/got_ic.hex"(N); fi
  exit 0
fi
if [[ ${1:-} == --chain ]]; then
  OUT=$2; CNAME=$3; CASE=$4; BUNDLE=$5; JT=${6:-7200}; ENGINE=${7:-verilator}
  cdir="$OUT/jobs/$CNAME"
  mkdir -p "$cdir"
  : > "$cdir/judge.txt"
  nodes=(${=$(python3 -B "$GEN" chainnodes "${CNAME#chain.}")})
  step=0
  for gid in $nodes; do
    d=$(python3 -B "$GEN" chainstep "$BUNDLE" "$cdir" "${CNAME#chain.}" $step --case $CASE 2>"$cdir/gen.err.$step") || { print "ERROR $CNAME step $step: generator failed (see $cdir/gen.err.$step)" >> "$cdir/judge.txt"; exit 0; }
    s0=$SECONDS
    if [[ $ENGINE == verilator ]]; then
      ( cd "$d" && tmo $JT "$(vl_img base)" +vec="$d/vec" +dump="$d/got.hex" > run.log 2>&1; echo $? > vvp.rc )
    else
      ( cd "$d" && tmo $JT vvp -n "$(ic_img base)" +vec="$d/vec" +dump="$d/got.hex" > run.log 2>&1; echo $? > vvp.rc )
    fi
    print $(( SECONDS - s0 )) > "$d/wall.txt"
    python3 -B "$GEN" judge "$d" >> "$cdir/judge.txt" 2>&1
    python3 -B "$GEN" assemble "$d" "$d/tensor.bin" >> "$cdir/judge.txt" 2>&1 || true
    python3 -B - "$d" >> "$cdir/judge.txt" 2>&1 <<'PYEOF'
import json, os, sys
d = sys.argv[1]
r = json.load(open(os.path.join(d, "result.json")))
r["tensor_ok"] = bool(r.get("tensor_ok")) and os.path.isfile(os.path.join(d, "tensor.bin"))
json.dump(r, open(os.path.join(d, "result.json"), "w"))
PYEOF
    [[ -z ${CG_KEEP:-} ]] && rm -f "$d"/vec/*.hex(N) "$d/got.hex"(N)
    (( step++ ))
  done
  exit 0
fi

# ------------------------------------------------------------------ self-test
if [[ ${1:-} == --selftest ]]; then
  for t in python3; do (( $+commands[$t] )) || { print "BLOCKED: $t not found in PATH"; print "CANONICAL_GOLDEN selftest: BLOCKED"; exit 4; }; done
  out=$(python3 -B "$GEN" selftest 2>&1); rc=$?
  print -r -- "$out"
  [[ $out == *"GEN_GOLD selftest: PASS"* && $rc == 0 ]] || { print "CANONICAL_GOLDEN selftest: FAIL"; exit 1; }
  print "CANONICAL_GOLDEN selftest: PASS"
  exit 0
fi

# ------------------------------------------------------------------ options
LONG=0; CASES=case00,case01; PARTS=nodes,stress,variants,credit,chain,neg,xcheck; JOBS=2; BUNDLE=""; ONLY=""; JT=7200
ENGINE=verilator; (( $+commands[verilator] )) || ENGINE=icarus
while (( $# > 0 )); do
  case $1 in
    --long) LONG=1; shift;;
    --cases) CASES=$2; shift 2;;
    --parts) PARTS=$2; shift 2;;
    --jobs) JOBS=$2; shift 2;;
    --bundle) BUNDLE=$2; shift 2;;
    --only) ONLY=$2; shift 2;;
    --timeout) JT=$2; shift 2;;
    --engine) ENGINE=$2; shift 2;;
    -h|--help) sed -n '2,30p' "$SELF"; exit 2;;
    -*) print -u2 "unknown option $1"; exit 2;;
    *) break;;
  esac
done
(( $# == 1 )) || { sed -n '2,30p' "$SELF"; exit 2; }
[[ $JOBS == <1-> ]] || JOBS=2
[[ $ENGINE == (verilator|icarus) ]] || { print -u2 "--engine must be verilator or icarus"; exit 2; }
OUT=${1:a}
[[ $OUT == *" "* ]] && { print -u2 "OUTDIR must not contain spaces: $OUT"; exit 2; }
mkdir -p "$OUT/jobs" "$OUT/build" || exit 2
: > "$OUT/verdicts.txt"
say() { print -r -- "$*" | tee -a "$OUT/verdicts.txt"; }
block() { say "BLOCKED: $1"; say "CANONICAL_GOLDEN: BLOCKED"; exit 4; }
SECONDS=0

for t in iverilog vvp python3 shasum; do (( $+commands[$t] )) || block "$t not found in PATH"; done
if [[ $ENGINE == verilator ]]; then (( $+commands[verilator] )) || block "verilator not found in PATH (use --engine icarus)"; fi
[[ -r $PRIM ]] || block "vendor model prim_sim.v not found at $PRIM"
[[ -r $PINS/prim_sim.sha256 ]] || block "pin file $PINS/prim_sim.sha256 not found"
got=$(shasum -a 256 "$PRIM" | cut -c1-64); want=$(cut -c1-64 "$PINS/prim_sim.sha256")
[[ $got == $want ]] || block "vendor model SHA-256 mismatch (got $got, pinned $want)"
[[ -d $RTL ]] || block "canonical RTL directory $RTL not found"
for m in $RTL_FILES; do [[ -r $RTL/$m.v ]] || block "canonical RTL file $RTL/$m.v missing"; done
srcs=(); for m in $RTL_FILES; do srcs+=("$RTL/$m.v"); done
say "vendor model $PRIM"
say "  SHA-256 $got matches pins/prim_sim.sha256"
say "iverilog: $(iverilog -V 2>&1 | head -1)"
if [[ $ENGINE == verilator ]]; then say "verilator: $(verilator --version)"; fi
say "mode: $([[ $LONG == 1 ]] && print long || print default), engine $ENGINE, cases $CASES, parts $PARTS, $JOBS parallel simulations"

# ------------------------------------------------------------------ golden data present? (BLOCKED before anything expensive)
gpre=$(python3 -B "$GEN" precheck 2>&1); grc=$?
(( grc == 3 )) && block "${gpre#BLOCKED: }"
(( grc == 0 )) || { say "$gpre"; say "CANONICAL_GOLDEN: FAIL nodes=0 commands=0 errors=1 (golden precheck)"; exit 1; }

# ------------------------------------------------------------------ engine images (Verilator builds run in the background)
# an image is rebuilt only when the testbench, the canonical RTL, the vendor model or the flags changed
imgsha() { { cat "$TB" $srcs "$PRIM"; print -r -- "$*"; } | shasum -a 256 | cut -c1-64; }
vlbuild() {   # vlbuild <tag> [-DDEF...]   (three attempts: a build killed from outside is not a verdict)
  local tag=$1; shift
  local want; want=$(imgsha verilator "$@")
  if [[ -x $(vl_img $tag) && -r $OUT/build/vl_$tag.sha && $(<$OUT/build/vl_$tag.sha) == $want ]]; then return 0; fi
  local try
  for try in 1 2 3; do
    rm -rf "$OUT/build/vl_$tag" "$OUT/build/vl_$tag.fail"
    if verilator --binary --timing -O3 -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD -Wno-UNOPTFLAT -Wno-MULTIDRIVEN \
         --top-module tb_flow_gold -Mdir "$OUT/build/vl_$tag" -o tb_gold_vl --x-assign 0 --x-initial 0 -j 2 "$@" \
         "$TB" $srcs "$PRIM" > "$OUT/build/vl_$tag.log" 2>&1; then
      print -r -- "$want" > "$OUT/build/vl_$tag.sha"; return 0
    fi
    cp "$OUT/build/vl_$tag.log" "$OUT/build/vl_$tag.try$try.log" 2>/dev/null
  done
  print "VERILATOR BUILD FAIL $tag (3 attempts)" > "$OUT/build/vl_$tag.fail"
}
icbuild() {   # icbuild <tag> [-DDEF...]
  local tag=$1; shift
  local want; want=$(imgsha icarus "$@")
  if [[ -r $(ic_img $tag) && -r $OUT/build/ic_$tag.sha && $(<$OUT/build/ic_$tag.sha) == $want ]]; then return 0; fi
  rm -f "$OUT/build/ic_$tag.fail"
  iverilog -g2012 -Wno-timescale -s tb_flow_gold "$@" -o "$(ic_img $tag)" "$TB" $srcs "$PRIM" \
    > "$OUT/build/ic_$tag.log" 2>&1 && print -r -- "$want" > "$OUT/build/ic_$tag.sha" \
    || print "COMPILE FAIL $tag" > "$OUT/build/ic_$tag.fail"
}
typeset -A tagflags
tagflags[base]=""
tagflags[bulk256]="-DBULK256"
if [[ $ENGINE == verilator ]]; then
  ( vlbuild base ) &
fi

# ------------------------------------------------------------------ bundle (regenerated unless given)
if [[ -z $BUNDLE ]]; then
  BUNDLE="$OUT/bundle"
  say "bundle: gen_p10_bundle.sh $BUNDLE"
  sh "$ROOT/firmware/target/ae350_smoke/tools/gen_p10_bundle.sh" "$BUNDLE" > "$OUT/bundle.log" 2>&1
  brc=$?
  say "  $(tail -1 "$OUT/bundle.log")"
  if (( brc != 0 )); then
    grep -q "BLOCKED\|no C compiler" "$OUT/bundle.log" && block "bundle generation: $(tail -1 "$OUT/bundle.log")"
    say "CANONICAL_GOLDEN: FAIL nodes=0 commands=0 errors=1 (bundle generation, see $OUT/bundle.log)"; exit 1
  fi
fi
pre=$(python3 -B "$GEN" precheck "$BUNDLE" 2>&1); prc=$?
say "$pre"
(( prc == 3 )) && block "${pre#BLOCKED: }"
(( prc == 0 )) || { say "CANONICAL_GOLDEN: FAIL nodes=0 commands=0 errors=1 (precheck)"; exit 1; }
sc=$(python3 -B "$GEN" selfcheck "$BUNDLE" 2>&1); src=$?
say "${sc##*$'\n'}"
if (( src != 0 )); then print -r -- "$sc" | tee -a "$OUT/verdicts.txt"; say "CANONICAL_GOLDEN: FAIL nodes=0 commands=0 errors=1 (bundle selfcheck)"; exit 1; fi

# ------------------------------------------------------------------ legacy matrix (optional)
legacy_err=0
if [[ ,$PARTS, == *,legacy,* ]]; then
  say "legacy: run_canonical_flow.sh $OUT/legacy"
  leg=$(CF_JOBS=$JOBS zsh "$HERE/run_canonical_flow.sh" "$OUT/legacy" 2>&1 | tail -1)
  say "  $leg"
  [[ $leg == "CANONICAL_FLOW: PASS checks="(38|40)" errors=0" ]] || { legacy_err=1; say "ERROR legacy matrix: $leg"; }
fi
PARTS_SIM=${PARTS//,legacy/}; PARTS_SIM=${PARTS_SIM//legacy,/}; PARTS_SIM=${PARTS_SIM//legacy/}

# ------------------------------------------------------------------ plan: every vector directory
if [[ -n $PARTS_SIM ]]; then
  rm -rf "$OUT/jobs"; mkdir -p "$OUT/jobs"     # no stale result of an earlier run can be judged again (build/ is a cache)
  planargs=(--cases "$CASES" --parts "$PARTS_SIM" --engine "$ENGINE")
  (( LONG )) && planargs+=(--long)
  [[ -n $ONLY ]] && planargs+=(--only "$ONLY")
  plan=$(python3 -B "$GEN" plan "$BUNDLE" "$OUT/jobs" $planargs 2>&1); prc=$?
  say "${plan##*$'\n'}"
  if (( prc != 0 )); then print -r -- "$plan" | tail -20 | tee -a "$OUT/verdicts.txt"; say "CANONICAL_GOLDEN: FAIL nodes=0 commands=0 errors=1 (plan)"; exit 1; fi
  say "plan elapsed: ${SECONDS}s"

  # ---------------------------------------------------------------- the images this plan needs
  need=(base)
  while IFS='|' read -r jid grp gid case_ defs plus expect ncmd pix; do
    [[ -z $jid || -z $defs ]] && continue
    t=${${defs//,/_}:l}
    need+=($t)
  done < "$OUT/jobs/jobs.tsv"
  need=(${(u)need})
  for tag in $need; do (( ${+tagflags[$tag]} )) || block "no build flags for testbench variant $tag"; done
  if [[ $ENGINE == verilator ]]; then
    for tag in $need; do [[ $tag == base ]] || { ( vlbuild $tag ${=tagflags[$tag]} ) & }; done
    wait
    vlfail=("$OUT"/build/vl_*.fail(N))
    if (( ${#vlfail} )); then for ff in $vlfail; do say "ERROR $(<$ff) (see ${ff%.fail}.log)"; done; say "CANONICAL_GOLDEN: FAIL nodes=0 commands=0 errors=1 (verilator build)"; exit 1; fi
    if [[ ,$PARTS_SIM, == *,xcheck,* || ,$PARTS_SIM, == *,neg,* ]]; then for tag in $need; do icbuild $tag ${=tagflags[$tag]}; done; fi
  else
    for tag in $need; do icbuild $tag ${=tagflags[$tag]}; done
  fi
  icfail=("$OUT"/build/ic_*.fail(N))
  if (( ${#icfail} )); then for ff in $icfail; do say "ERROR $(<$ff) (see ${ff%.fail}.log)"; done; say "CANONICAL_GOLDEN: FAIL nodes=0 commands=0 errors=1 (compile)"; exit 1; fi
  say "testbench image(s) ready [$ENGINE]: ${need} (${SECONDS}s)"

  # ---------------------------------------------------------------- run: simulations, JOBS at a time
  ids=(${(f)"$(cut -d'|' -f1 "$OUT/jobs/jobs.tsv")"})
  say "running ${#ids} simulations ($JOBS at a time, timeout ${JT}s each)"
  print -rl -- $ids | xargs -P $JOBS -I{} zsh "$SELF" --worker "$OUT" {} $JT $ENGINE
  if [[ -s $OUT/jobs/chains.tsv ]]; then
    chains=(${(f)"$(<$OUT/jobs/chains.tsv)"})
    say "running ${#chains} multi-node chains"
    for c in $chains; do print -r -- "${c%%|*} ${c##*|}"; done | xargs -P $JOBS -L 1 sh -c 'zsh "$0" --chain "$1" "$5" "$6" "$2" "$3" "$4"' "$SELF" "$OUT" "$BUNDLE" "$JT" "$ENGINE"
  fi
  # ---------------------------------------------------------------- judge lines in plan order
  for jid in $ids; do
    jf="$OUT/jobs/$jid/judge.txt"
    if [[ -r $jf ]]; then say "$(head -1 "$jf")"; else say "ERROR $jid: no judge output"; fi
  done
  for c in ${(f)"$(cat "$OUT/jobs/chains.tsv" 2>/dev/null)"}; do
    jf="$OUT/jobs/${c%%|*}/judge.txt"; [[ -r $jf ]] && grep -E "^(OK|ERROR)" "$jf" | while read -r l; do say "$l"; done
  done
fi

# ------------------------------------------------------------------ verdict
say "elapsed: ${SECONDS}s (plan + build + simulate + judge, $JOBS parallel simulations, engine $ENGINE)"
sumargs=(--cases "$CASES" --parts "$PARTS_SIM"); [[ -n $ONLY ]] && sumargs+=(--only-nodes)
python3 -B "$GEN" summary "$OUT/jobs" $sumargs > "$OUT/summary.txt" 2>&1; src=$?
tee -a "$OUT/verdicts.txt" < "$OUT/summary.txt"
if (( legacy_err )); then say "CANONICAL_GOLDEN: FAIL nodes=0 commands=0 errors=1 (legacy matrix)"; exit 1; fi
exit $src
