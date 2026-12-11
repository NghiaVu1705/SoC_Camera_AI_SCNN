#!/bin/bash
# =============================================================================
# stage_run.sh - run one ORFS stage under a wall-clock / peak-RSS monitor.
#
#   stage_run.sh <tier> <stage> <logdir> <csv> -- <command...>
#
# Appends one row to <csv>:
#   tier,stage,start_utc,end_utc,wall_s,peak_rss_mb,rc,log
#
# peak_rss_mb is the peak of the summed RSS over the *process tree of this
# stage only* (make -> openroad/yosys/klayout children), sampled every second.
# Concurrent flows on the same machine therefore do not pollute the number.
# The live log is written under $TMPDIR/asic_flow_logs/<tier>/ (iCloud can
# unmount a file mid-write) and a copy is published to <logdir>/<stage>.log.
# The exit code of the wrapped command is preserved.
# =============================================================================
set -uo pipefail

TIER="${1:?usage: stage_run.sh tier stage logdir csv -- cmd...}"
STAGE="${2:?}"
LOGDIR="${3:?}"
CSV="${4:?}"
shift 4
[ "${1:-}" = "--" ] && shift
[ $# -gt 0 ] || { echo "stage_run.sh: no command" >&2; exit 2; }

mkdir -p "$LOGDIR" "$(dirname "$CSV")" || exit 1
RUNLOG_DIR="${TMPDIR:-/tmp}/asic_flow_logs/${TIER}"
mkdir -p "$RUNLOG_DIR" || exit 1
LOG="$RUNLOG_DIR/${STAGE}.log"
PUB_LOG="$LOGDIR/${STAGE}.log"
PEAKF="$(mktemp "${TMPDIR:-/tmp}/rss_peak.XXXXXX")"
echo 0 > "$PEAKF"

START_ISO=$(date -u +%Y-%m-%dT%H:%M:%SZ)
T0=$(date +%s)
echo "===== [$(date '+%H:%M:%S')] stage $STAGE ($TIER) start: $*" > "$LOG"
"$@" >> "$LOG" 2>&1 &
CMDPID=$!

sample() {
  local peak=0 cur
  while kill -0 "$CMDPID" 2>/dev/null; do
    cur=$(ps -Ao pid=,ppid=,rss= 2>/dev/null | awk -v root="$CMDPID" '
      { pid[NR]=$1; par[NR]=$2; rss[NR]=$3; n=NR }
      END {
        marked[root]=1
        for (pass=0; pass<25; pass++) {
          ch=0
          for (i=1;i<=n;i++)
            if (!(pid[i] in marked) && (par[i] in marked)) { marked[pid[i]]=1; ch=1 }
          if (!ch) break
        }
        s=0
        for (i=1;i<=n;i++) if (pid[i] in marked) s+=rss[i]
        printf "%d", s
      }')
    cur=${cur:-0}
    if [ "$cur" -gt "$peak" ]; then
      peak=$cur
      printf '%d\n' "$peak" > "$PEAKF" 2>/dev/null || true
    fi
    sleep 1
  done
}
sample &
SAMPLER=$!

wait "$CMDPID"
RC=$?
T1=$(date +%s)
END_ISO=$(date -u +%Y-%m-%dT%H:%M:%SZ)
WALL=$((T1 - T0))
kill $SAMPLER 2>/dev/null
wait $SAMPLER 2>/dev/null
PEAK_KB=$(cat "$PEAKF" 2>/dev/null || echo 0)
PEAK_MB=$((PEAK_KB / 1024))
rm -f "$PEAKF"

cp -f "$LOG" "$PUB_LOG" 2>/dev/null || true
[ -f "$CSV" ] || echo "tier,stage,start_utc,end_utc,wall_s,peak_rss_mb,rc,log" > "$CSV"
echo "$TIER,$STAGE,$START_ISO,$END_ISO,$WALL,$PEAK_MB,$RC,$PUB_LOG" >> "$CSV"

echo "===== [$(date '+%H:%M:%S')] stage $STAGE ($TIER) rc=$RC wall=${WALL}s peak_rss=${PEAK_MB}MB log=$PUB_LOG" >> "$LOG"
cp -f "$LOG" "$PUB_LOG" 2>/dev/null || true
echo "[$STAGE] $TIER rc=$RC wall=${WALL}s peak_rss=${PEAK_MB}MB"
if [ $RC -ne 0 ]; then
  echo "[FAIL] stage $STAGE exited rc=$RC - last 20 lines of $LOG:" >&2
  tail -20 "$LOG" >&2
fi
exit $RC
