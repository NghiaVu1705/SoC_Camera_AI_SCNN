#!/bin/bash
# =============================================================================
# fmax_sweep.sh - measure the real Fmax of a routed tier by sweeping the clock
# period over its 6_final.odb (STA on the extracted parasitics, one OpenROAD
# process per period; see scripts/fmax_sweep.tcl).
#
#   fmax_sweep.sh --design <tier> [--periods "400 300 250 200"] [--variant base]
#
# The liberty list is taken from the flow's own Yosys log, so the sweep uses
# exactly the corner the flow used (ORFS asap7 defaults to CORNER=BC / FF).
# Output: Report-OpenROAD/<tier>/fmax_sweep.json (+ .tsv and .log)
# =============================================================================
set -uo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "$HERE/.." && pwd)"
FLOW="${FLOW_DIR:-$HOME/Documents/OpenROAD/ORFS_Source/flow}"
DESIGN=""
ODB_OVERRIDE=""
VARIANT="${FLOW_VARIANT:-base}"
PERIODS=""
while [ $# -gt 0 ]; do
  case "$1" in
    --design) DESIGN="$2"; shift 2 ;;
    --periods) PERIODS="$2"; shift 2 ;;
    --variant) VARIANT="$2"; shift 2 ;;
    --odb) ODB_OVERRIDE="$2"; shift 2 ;;
    --flow) FLOW="$2"; shift 2 ;;
    -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[ -n "$DESIGN" ] || { echo "usage: $0 --design <tier>" >&2; exit 2; }

CFG="$ROOT/designs/$DESIGN/config.mk"
TOP="$(sed -n 's/^export DESIGN_NAME[[:space:]]*=[[:space:]]*\(.*\)/\1/p' "$CFG" | tail -1)"
[ -n "$TOP" ] || { echo "FATAL: no DESIGN_NAME in $CFG" >&2; exit 1; }
DEF_PS="$(sed -n 's/^CLK_PERIOD_PS[[:space:]]*[?:]*=[[:space:]]*\([0-9][0-9]*\).*/\1/p' "$CFG" | tail -1)"
RES="$FLOW/results/asap7/$TOP/$VARIANT"
ODB="${ODB_OVERRIDE:-}"
if [ -z "$ODB" ]; then
  for cand in 6_final.odb 5_route.odb 4_cts.odb 3_place.odb 2_floorplan.odb; do
    [ -f "$RES/$cand" ] && { ODB="$RES/$cand"; break; }
  done
fi
SPEF="$RES/6_final.spef"
[ -f "$SPEF" ] || SPEF=""
OUT="$ROOT/Report-OpenROAD/$DESIGN/fmax_sweep.json"
CSV="$OUT.tsv"
LOG="$ROOT/Report-OpenROAD/$DESIGN/fmax_sweep.log"
[ -n "$ODB" ] && [ -f "$ODB" ] || { echo "FATAL: no ODB for $TOP/$VARIANT (run floorplan first)" >&2; exit 1; }
mkdir -p "$(dirname "$OUT")"

# OpenROAD's Tcl script loader splits on spaces: hand it a space-free path.
SAFE_LINK=/tmp/SoC_Camera_AI_ASIC
TCL_SCRIPT="$HERE/fmax_sweep.tcl"
if [ "$(readlink "$SAFE_LINK" 2>/dev/null)" = "$ROOT" ] && [ -f "$SAFE_LINK/scripts/fmax_sweep.tcl" ]; then
  TCL_SCRIPT="$SAFE_LINK/scripts/fmax_sweep.tcl"
fi

OR_BIN="${OPENROAD_BIN:-$(command -v openroad 2>/dev/null || echo "$HOME/Documents/OpenROAD/ORFS_Source/tools/install/OpenROAD/bin/openroad")}"
[ -x "$OR_BIN" ] || { echo "FATAL: openroad not found (set OPENROAD_BIN)" >&2; exit 1; }

YLOG="$FLOW/logs/asap7/$TOP/$VARIANT/1_2_yosys.log"
LIBS="$(grep -h -o "\-liberty [^ ]*" "$YLOG" 2>/dev/null | awk '{print $2}' | sort -u | tr '\n' ' ')"
if [ -z "$LIBS" ]; then
  echo "FATAL: no '-liberty' entries in $YLOG" >&2
  exit 1
fi

if [ -z "$PERIODS" ]; then
  PERIODS="$DEF_PS $((DEF_PS * 3 / 4)) $((DEF_PS / 2)) $((DEF_PS / 3)) $((DEF_PS / 4)) $((DEF_PS / 6))"
fi

export FMAX_OR="$OR_BIN" FMAX_TCL="$TCL_SCRIPT"
export ODB_FILE="$ODB" SPEF_FILE="$SPEF"
export SDC_FILE="$ROOT/designs/$DESIGN/constraint.sdc"
export LIB_FILES="$LIBS"
echo "[FMAX] design=$DESIGN top=$TOP variant=$VARIANT"
echo "[FMAX] odb=$ODB"
echo "[FMAX] periods(ps): $PERIODS"
echo "[FMAX] libs: $LIBS"
: > "$CSV"
: > "$LOG"

for p in $PERIODS; do
  line=$(PERIOD_PS="$p" "$OR_BIN" -no_init -exit "$TCL_SCRIPT" 2>&1 \
         | grep -E "^FMAX_SWEEP" | tail -1)
  if [ -z "$line" ]; then
    echo "[FMAX] $p ps: FAILED to compute" | tee -a "$LOG"
    continue
  fi
  echo "$line" >> "$LOG"
  wns=$(echo "$line" | sed -n 's/.*wns_ps=\([-0-9.]*\).*/\1/p')
  tns=$(echo "$line" | sed -n 's/.*tns_ps=\([-0-9.]*\).*/\1/p')
  printf '%s\t%s\t%s\n' "$p" "$wns" "$tns" >> "$CSV"
  printf '  %8s ps  WNS %10s ps  TNS %12s ps  %s\n' "$p" "$wns" "$tns" \
         "$(awk -v w="$wns" 'BEGIN{print (w>=0)?"MET":"violated"}')"
done

if [ ! -s "$CSV" ]; then
  echo "[FMAX] FAILED: no sweep point computed (see $LOG)" >&2
  exit 1
fi

python3 - "$CSV" "$OUT" "$ODB" "$SPEF" <<'PYEOF'
import json, sys
csv, out, odb, spef = sys.argv[1:5]
rows = []
for line in open(csv):
    parts = line.split()
    if len(parts) == 3:
        rows.append((float(parts[0]), float(parts[1]), float(parts[2])))
rows.sort()
d = {"odb": odb, "spef": spef,
     "sweep": {str(int(p)): {"wns_ps": w, "tns_ps": t} for p, w, t in rows},
     "note": "setup WNS per clock period on the routed database, propagated clock, "
             "extracted parasitics; Fmax = 1e6/(largest MET period)"}
json.dump(d, open(out, "w"), indent=2)
met = [p for p, w, _ in rows if w >= 0]
vio = [p for p, w, _ in rows if w < 0]
print("  => coarse sweep: %d MET point(s), %d violated" % (len(met), len(vio)))
PYEOF
# --- bisection to the real crossing point -----------------------------------
python3 - "$OUT" "$ROOT/Report-OpenROAD/$DESIGN" "$CFG" <<'PYEOF'
import json, os, re, subprocess, sys
out, rep_dir, cfg = sys.argv[1:4]
d = json.load(open(out))
pts = sorted((float(k), v["wns_ps"]) for k, v in d["sweep"].items())
met = [p for p, w in pts if w >= 0]
vio = [p for p, w in pts if w < 0]
if not met or not vio:
    print("  => crossing outside the sweep range; no bisection")
    raise SystemExit(0)
hi = min(met)          # smallest period that still METs
lo = max(vio)          # largest period that violates
print(f"  bisection between {lo:.0f} ps (violated) and {hi:.0f} ps (MET)")
env = dict(os.environ)
tcl = os.environ.get("FMAX_TCL", "")
root = os.path.dirname(rep_dir)
for _ in range(8):
    mid = (lo + hi) / 2.0
    e = dict(env, PERIOD_PS=str(mid))
    r = subprocess.run([os.environ["FMAX_OR"], "-no_init", "-exit", tcl],
                       capture_output=True, text=True, env=e)
    lines = [l for l in (r.stdout + r.stderr).splitlines() if l.startswith("FMAX_SWEEP")]
    if not lines:
        print("  bisection point failed to run")
        break
    wns = float(re.search(r"wns_ps=([-0-9.]+)", lines[-1]).group(1))
    d["sweep"][str(int(round(mid)))] = {"wns_ps": wns, "tns_ps": None}
    if wns >= 0:
        hi = mid            # MET: the design closes at this period
    else:
        lo = mid
    print(f"    {mid:9.1f} ps  WNS {wns:9.1f} ps  -> bracket [{lo:.1f}, {hi:.1f}]")
d["bisection_period_ps"] = hi
d["fmax_mhz"] = 1e6 / hi if hi > 0 else None
d["crossing_bracket_ps"] = [lo, hi]
json.dump(d, open(out, "w"), indent=2)
print("  => measured Fmax = %.1f MHz (closes at %.1f ps; %.1f ps violates)"
      % (d["fmax_mhz"], hi, lo))
PYEOF
echo "[FMAX] -> $OUT"
