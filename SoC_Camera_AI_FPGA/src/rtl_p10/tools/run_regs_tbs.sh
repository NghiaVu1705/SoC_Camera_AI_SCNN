#!/bin/zsh
# run_regs_tbs.sh - regression of the ENGINE-slot register layer (WP-REGS) and of the traffic core (P8-08b).
#
#   run_regs_tbs.sh <apbdec|camr|outr|traf|traffic|ddrx|irqx|map|all|table> [OUTDIR] (default OUTDIR /tmp/eits_p10_regs_tbs)
#
#   apbdec   tb_eits_p10_regs_apbdec  eits_p10_apb_dec: decode of every 64-byte granule, registered select, PREADY/PSLVERR mux
#   camr     tb_eits_p10_regs_camr    eits_p10_regs_camr (CAMR 0x240): ring base, cumulative ACK, sticky bits, FRAME_BASE, events
#   outr     tb_eits_p10_regs_outr    eits_p10_regs_outr (OUTR 0x280): head-ring ACK pulse, commits, ACK_ERR
#   traf     tb_eits_p10_regs_traf    eits_p10_regs_traf around the real core: clamps, closed loop, FAULT, firmware hang
#   traffic  tb_eits_p10_traffic      eits_p10_traffic alone: CR-P0-15 / Q1 enforced by the core (scaled time, scoreboard)
#   ddrx     tb_eits_p10_regs_ddrx    eits_p10_regs_ddrx (DDRX 0x300): status, edge-captured sticky bits, ERR_CNT, CTRL
#   irqx     tb_eits_p10_regs_irqx    eits_p10_regs_irqx (IRQX 0x340): FORCE, CAUSE, EN, vid_err synchroniser
#   map      tb_eits_p10_regs_map     whole slot: decoder + 5 blocks + real CSR + real PRE, oracle walk, interrupt chain
#   all      every TB above
#   table    only generate regmap_table.txt for the map TB
# Every TB prints "TB_P10_<NAME>: PASS checks=N errors=0" (or FAIL) and exits non-zero on failure; this script exits 0 only if
# every selected run printed PASS.  The last line is "regs: PASS|FAIL (out=<dir>)".
# The register oracle Verification/oracle/p10_engine_regmap.json is converted (with consistency checks: fields tile 31:0,
# resets inside their fields, offsets inside their blocks, decode table tiles 0x000..0xFFF) into the table that the map TB reads
# through +REGTAB.  Nothing is written inside the package: builds, tables and logs live below OUTDIR.
# Environment: JOBS (parallel simulations, default 2, never more than 2)   LINT=1 (Verilator -Wall --lint-only of every RTL
#   file of the lane: any warning in an eits_p10_apb_dec / eits_p10_regs_* / eits_p10_traffic source fails)
#   SIMS="iverilog verilator" (default iverilog; with verilator the short TBs apbdec/camr/outr/ddrx/irqx also run there)
set -u
HERE=${0:A:h}
SRC=${HERE:h}                  # src/rtl_p10
PKG=${SRC:h:h}                 # SoC_Camera_AI_FPGA
TBD=$SRC/tb
SOC=$SRC/../rtl_soc
JSON=$PKG/Verification/oracle/p10_engine_regmap.json
WHAT=${1:-all}
OUT=${2:-/tmp/eits_p10_regs_tbs}
JOBS=${JOBS:-2}; (( JOBS > 2 )) && JOBS=2
SIMS=${SIMS:-iverilog}
mkdir -p "$OUT" || exit 2
SUM=$OUT/summary.txt
: > "$SUM"
tools=(python3)
[[ $WHAT != table ]] && tools+=(iverilog vvp)
for t in $tools; do command -v $t > /dev/null || { echo "BLOCKED: $t not found"; echo "regs: BLOCKED"; exit 3; }; done

# ---- file sets
DEC=$SRC/eits_p10_apb_dec.v
CAMR=$SRC/eits_p10_regs_camr.v
OUTR=$SRC/eits_p10_regs_outr.v
TRAFR=$SRC/eits_p10_regs_traf.v
TRAFC=$SRC/eits_p10_traffic.v
DDRX=$SRC/eits_p10_regs_ddrx.v
IRQX=$SRC/eits_p10_regs_irqx.v
SYNC1=$SOC/vid/eits_vid_sync1.v
CHK=$TBD/tb_eits_p10_regs_trafchk.v
typeset -A TOP
TOP=( apbdec tb_eits_p10_regs_apbdec  camr tb_eits_p10_regs_camr  outr tb_eits_p10_regs_outr  traf tb_eits_p10_regs_traf
      traffic tb_eits_p10_traffic  ddrx tb_eits_p10_regs_ddrx  irqx tb_eits_p10_regs_irqx  map tb_eits_p10_regs_map )
# one array per TB (the package path contains blanks when it is not reached through the /tmp alias)
F_apbdec=( "$TBD/tb_eits_p10_regs_apbdec.v" "$DEC" )
F_camr=(   "$TBD/tb_eits_p10_regs_camr.v" "$CAMR" )
F_outr=(   "$TBD/tb_eits_p10_regs_outr.v" "$OUTR" )
F_traf=(   "$TBD/tb_eits_p10_regs_traf.v" "$CHK" "$TRAFR" "$TRAFC" )
F_traffic=( "$TBD/tb_eits_p10_traffic.v" "$CHK" "$TRAFC" )
F_ddrx=(   "$TBD/tb_eits_p10_regs_ddrx.v" "$DDRX" )
F_irqx=(   "$TBD/tb_eits_p10_regs_irqx.v" "$IRQX" "$SYNC1" )
F_map=(    "$TBD/tb_eits_p10_regs_map.v" "$DEC" "$CAMR" "$OUTR" "$TRAFR" "$TRAFC" "$DDRX" "$IRQX" "$SYNC1"
           "$SRC/eits_p10_csr.v" "$SRC/eits_p10_crc8_120.v" "$SRC/eits_p10_preprocess.v" )
P_apbdec=(); P_camr=(); P_outr=(); P_traf=(); P_traffic=(); P_ddrx=(); P_irqx=()
P_map=( "+REGTAB=$OUT/regmap_table.txt" )

# ---- register oracle -> table (with consistency checks)
make_table() {
  python3 -B - "$JSON" "$OUT/regmap_table.txt" <<'PYEOF'
import json, sys

def mask(bits):
    if ":" in bits:
        hi, lo = [int(x) for x in bits.split(":")]
    else:
        hi = lo = int(bits)
    return ((1 << (hi - lo + 1)) - 1) << lo

def main(src, dst):
    doc = json.load(open(src))
    assert doc["schema"] == "eits-p10-engine-regmap/1", "unknown schema"
    lines, errs, seen = [], [], set()
    walk_code = {"none": 0, "reset": 1, "full": 2}
    for bname, blk in doc["blocks"].items():
        base, span = int(blk["base"], 16), int(blk["span"], 16)
        for reg in blk["regs"]:
            off = int(reg["offset"], 16)
            nm = bname + "." + reg["name"]
            if not (base <= off < base + span) or off % 4:
                errs.append("%s: offset %s outside the block or unaligned" % (nm, reg["offset"]))
            if off in seen:
                errs.append("%s: duplicate offset %s" % (nm, reg["offset"]))
            seen.add(off)
            cover = rd = wr = w1c = pulse = rst = rstm = 0
            mode, cmin, cmax = 0, 0, 0
            for f in reg["fields"]:
                m = mask(f["bits"])
                if cover & m:
                    errs.append("%s.%s: overlapping fields" % (nm, f["name"]))
                cover |= m
                acc = f["access"]
                if f["reset"] is not None:
                    r = int(f["reset"], 16)
                    if r & ~m & 0xFFFFFFFF:
                        errs.append("%s.%s: reset %s outside the field" % (nm, f["name"], f["reset"]))
                    rst |= r
                    rstm |= m
                if acc in ("RO", "RW", "W1C", "RW_CLAMP", "RW_CONST"):
                    rd |= m
                if acc == "RW":
                    wr |= m
                elif acc == "W1C":
                    w1c |= m
                elif acc == "WO_PULSE":
                    pulse |= m
                elif acc == "RW_CLAMP":
                    mode, cmin, cmax = 1, f["min"], f["max"]
                    if m != 0xFFFFFFFF:
                        errs.append("%s: RW_CLAMP must span 31:0" % nm)
                elif acc == "RW_CONST":
                    mode, cmin, cmax = 2, f["value"], f["value"]
                    if m != 0xFFFFFFFF:
                        errs.append("%s: RW_CONST must span 31:0" % nm)
                elif acc not in ("RO", "WO", "RSVD"):
                    errs.append("%s.%s: unknown access %s" % (nm, f["name"], acc))
            if cover != 0xFFFFFFFF:
                errs.append("%s: fields do not cover 31:0 (0x%08X)" % (nm, cover))
            lines.append("%03X %d %d %08X %08X %08X %08X %08X %08X %d %d %s" % (
                off, walk_code[reg["walk"]], mode, rst, rstm, rd, wr, w1c, pulse, cmin, cmax, nm.replace(" ", "_")))
    pos = 0
    for d in doc["decode"]:
        lo, hi = int(d["lo"], 16), int(d["hi"], 16)
        if lo != pos:
            errs.append("decode gap or overlap at 0x%03X" % pos)
        pos = hi + 1
    if pos != 0x1000:
        errs.append("decode table ends at 0x%03X" % pos)
    for d in doc["decode"]:
        if d["target"] in doc["blocks"]:
            b = doc["blocks"][d["target"]]
            lo, hi = int(d["lo"], 16), int(d["hi"], 16)
            if int(b["base"], 16) != lo or int(b["base"], 16) + int(b["span"], 16) - 1 != hi:
                errs.append("decode range of %s differs from the block base/span" % d["target"])
    if errs:
        for e in errs:
            print("REGMAP ERROR:", e)
        sys.exit(1)
    open(dst, "w").write("\n".join(sorted(lines, key=lambda l: int(l.split()[0], 16))) + "\n")
    print("regmap table: %d registers, %d decode ranges" % (len(lines), len(doc["decode"])))

main(sys.argv[1], sys.argv[2])
PYEOF
}

if [[ $WHAT == table ]]; then
  make_table
  exit $?
fi

rc_all=0
# run_one <name> <sim>   (iverilog | verilator); prints the verdict line to the summary
run_one() {
  local n=$1 sim=${2:-iverilog}
  local top=${TOP[$n]}
  local tag=${n}_$sim
  local rc line
  local -a files plus
  files=( "${(@P)${:-F_$n}}" )
  plus=( "${(@P)${:-P_$n}}" )
  if [[ $sim == iverilog ]]; then
    iverilog -g2012 -Wall -Wno-timescale -s $top -o "$OUT/$tag.vvp" "${files[@]}" > "$OUT/$tag.compile.log" 2>&1
    rc=$?
    if (( rc != 0 )); then echo "regs_$tag: COMPILE_FAIL rc=$rc (log $OUT/$tag.compile.log)" >> "$SUM"; echo 1 > "$OUT/$tag.bad"; return; fi
    ( cd "$OUT" && vvp -n "$OUT/$tag.vvp" "${plus[@]}" ) > "$OUT/$tag.run.log" 2>&1
    rc=$?
  else
    command -v verilator > /dev/null || { echo "regs_$tag: BLOCKED verilator not found" >> "$SUM"; echo 1 > "$OUT/$tag.bad"; return; }
    verilator --binary --timing -Wno-fatal -Wno-lint -Wno-style -Wno-TIMESCALEMOD --top-module $top -Mdir "$OUT/obj_$tag" -o V$tag \
      "${files[@]}" > "$OUT/$tag.compile.log" 2>&1
    rc=$?
    if (( rc != 0 )); then echo "regs_$tag: COMPILE_FAIL rc=$rc (log $OUT/$tag.compile.log)" >> "$SUM"; echo 1 > "$OUT/$tag.bad"; return; fi
    ( cd "$OUT" && "$OUT/obj_$tag/V$tag" "${plus[@]}" ) > "$OUT/$tag.run.log" 2>&1
    rc=$?
  fi
  line=$(grep -E "TB_P10_[A-Z_]+: (PASS|FAIL)" "$OUT/$tag.run.log" | tail -1)
  echo "regs_$tag: rc=$rc ${line:-NO_VERDICT}" >> "$SUM"
  if [[ $rc -ne 0 || "$line" != *PASS* ]]; then echo 1 > "$OUT/$tag.bad"; fi
}

if [[ $WHAT == all ]]; then names=( apbdec camr outr ddrx irqx traf map traffic ); else names=( ${(s:,:)WHAT} ); fi
for n in $names; do
  [[ -n ${TOP[$n]:-} ]] || { echo "usage: $0 <apbdec|camr|outr|traf|traffic|ddrx|irqx|map|all|table> [OUTDIR]"; echo "regs: FAIL (bad name $n)"; exit 2; }
done
setopt null_glob
rm -f "$OUT"/*.bad
if (( ${names[(Ie)map]} )); then
  make_table > "$OUT/regmap_table.log" 2>&1 || { cat "$OUT/regmap_table.log"; echo "regs: FAIL (register oracle inconsistent)"; exit 1; }
  echo "oracle: $(cat "$OUT/regmap_table.log")" >> "$SUM"
fi

# ---- optional Verilator -Wall lint of the lane's RTL
if [[ ${LINT:-0} == 1 ]]; then
  command -v verilator > /dev/null || { echo "BLOCKED: verilator not found"; echo "regs: BLOCKED"; exit 3; }
  for m in eits_p10_apb_dec eits_p10_regs_camr eits_p10_regs_outr eits_p10_regs_traf eits_p10_regs_ddrx eits_p10_regs_irqx eits_p10_traffic; do
    f=$SRC/$m.v; extra=""
    [[ $m == eits_p10_regs_irqx ]] && extra=$SYNC1
    verilator --lint-only -Wall --top-module $m $f $extra > "$OUT/lint_$m.log" 2>&1
    nw=$(grep -c "^%Warning.*\(eits_p10_apb_dec\|eits_p10_regs_\|eits_p10_traffic\)" "$OUT/lint_$m.log")
    ne=$(grep -c "^%Error" "$OUT/lint_$m.log")
    echo "lint $m: warnings=$nw errors=$ne" >> "$SUM"
    (( nw == 0 && ne == 0 )) || echo 1 > "$OUT/lint_$m.bad"
  done
fi

# ---- run: JOBS lanes (at most 2), the heaviest TB first; every lane works through its list one TB after the other
typeset -A WT
WT=( traffic 100 traf 10 map 4 camr 4 ddrx 4 apbdec 2 outr 2 irqx 2 )
typeset -a ordered
ordered=( ${(f)"$(for n in $names; do echo "${WT[$n]} $n"; done | sort -rn | cut -d' ' -f2)"} )
typeset -a lane_items; typeset -a lane_w
for (( l = 1; l <= JOBS; l++ )); do lane_items[$l]=""; lane_w[$l]=0; done
for n in $ordered; do
  best=1
  for (( l = 2; l <= JOBS; l++ )); do (( lane_w[l] < lane_w[best] )) && best=$l; done
  for sim in ${=SIMS}; do
    if [[ $sim == verilator && $n != (apbdec|camr|outr|ddrx|irqx) ]]; then continue; fi   # long TBs: Icarus only
    lane_items[$best]="${lane_items[$best]} $n:$sim"
    (( lane_w[best] += WT[$n] ))
  done
done
for (( l = 1; l <= JOBS; l++ )); do
  (
    for it in ${=lane_items[$l]}; do run_one ${it%%:*} ${it##*:}; done
  ) &
done
wait
bads=( "$OUT"/*.bad )
(( ${#bads} > 0 )) && rc_all=1
# every scheduled run must have left a verdict line (a lane that died early must not count as PASS)
nexp=0
for (( l = 1; l <= JOBS; l++ )); do nexp=$(( nexp + ${#${=lane_items[$l]}} )); done
ngot=$(grep -c "^regs_.*: rc=" "$SUM")
if (( ngot != nexp )); then echo "regs: expected $nexp verdict lines, found $ngot" >> "$SUM"; rc_all=1; fi
sort "$SUM"
echo "regs: $([[ $rc_all == 0 ]] && echo PASS || echo FAIL) (out=$OUT)"
exit $rc_all
