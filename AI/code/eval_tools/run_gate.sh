#!/bin/bash
# One gate opening for one or two public-round trainings that share the SAME data pins (run in parallel).
# usage: run_gate.sh <max_steps> "<label>|<task>|<train_public args...>" ["<label>|<task>|<args...>"]
# The gate is held through a lock directory; the config is restored (from HEAD, verified closed) only by the
# invocation that opened it (OPENED=1), so a refused second invocation never closes a running one's gate.
set -u
REPO=/Users/m1/Documents/EyeInTheSky_Next
T=/Users/m1/Documents/EITS-train-public-20261101
CFG=$REPO/configs/model_training.json
LOCK=$T/_tools/gate.lock
STEPS=$1; shift
cd "$REPO" || exit 9
OPENED=0; LOCKED=0
restore() {
  if [ "$OPENED" = 1 ]; then
    for attempt in 1 2 3; do
      git -C "$REPO" show HEAD:configs/model_training.json > "$CFG.restore.tmp" && mv "$CFG.restore.tmp" "$CFG"
      /usr/bin/python3 -I -B $T/_tools/gate_public.py state && { OPENED=0; break; }
      sleep 2
    done
    [ "$OPENED" = 0 ] || { echo "RESTORE FAILED: gate still open"; exit 8; }
  fi
  [ "$LOCKED" = 1 ] && rmdir "$LOCK"
}
trap restore EXIT
mkdir "$LOCK" 2>/dev/null || { echo "gate lock held by another run; nothing touched"; exit 6; }
LOCKED=1
get() { echo "$1" | /usr/bin/python3 -I -c "import json,sys; print(json.load(sys.stdin)['$2'])"; }
SPLIT=""; RECS=""; LABELS=""
for spec in "$@"; do
  IFS='|' read -r L K ARGS <<< "$spec"
  PINS=$(.venv/bin/python -B -m software.public_data.train_public --task "$K" $ARGS --print-pins) || exit 3
  echo "pins $L: $PINS"
  S=$(get "$PINS" approved_split_manifest_sha256); R=$(get "$PINS" approved_annotation_manifest_sha256)
  if [ -z "$SPLIT" ]; then SPLIT=$S; RECS=$R; else [ "$S" = "$SPLIT" ] && [ "$R" = "$RECS" ] || { echo "pins differ"; exit 5; }; fi
  LABELS="${LABELS:+$LABELS+}$L"
done
/usr/bin/python3 -I -B $T/_tools/gate_public.py open "$STEPS" "$SPLIT" "$RECS" "$LABELS" || exit 4
OPENED=1
echo "start: $(date '+%H:%M:%S')"
PIDS=()
for spec in "$@"; do
  IFS='|' read -r L K ARGS <<< "$spec"
  .venv/bin/python -B -m software.public_data.train_public --task "$K" --max-steps "$STEPS" --out "$T/runs/$L" $ARGS > "$T/runs/$L.log" 2>&1 &
  PIDS+=($!)
done
RCS=""
for pid in "${PIDS[@]}"; do wait "$pid"; RCS="$RCS $?"; done
echo "finish: $(date '+%H:%M:%S') rc:$RCS"
for rc in $RCS; do [ "$rc" = 0 ] || exit 7; done
exit 0
