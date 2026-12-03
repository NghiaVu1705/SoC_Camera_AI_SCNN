#!/bin/bash
# Two runs on the SAME built data (same pins) in parallel under one gate opening; the config is restored when both end.
# usage: run_public_pair.sh <built dir> <max_steps> "<labelA> <taskA> <argsA...>" "<labelB> <taskB> <argsB...>"
set -u
REPO=/Users/m1/Documents/EyeInTheSky_Next
T=/Users/m1/Documents/EITS-train-public-20261101
BUILT=$1; STEPS=$2; A=$3; B=$4
cd "$REPO" || exit 9
restore() { git -C "$REPO" checkout -- configs/model_training.json; /usr/bin/python3 -I -B $T/_tools/gate_public.py state; }
trap restore EXIT
read -r LA TA RA <<< "$A"; read -r LB TB RB <<< "$B"
PINS_A=$(.venv/bin/python -B -m software.public_data.train_public --task "$TA" --data "public:$BUILT" --print-pins) || exit 3
PINS_B=$(.venv/bin/python -B -m software.public_data.train_public --task "$TB" --data "public:$BUILT" --print-pins) || exit 3
get() { echo "$1" | /usr/bin/python3 -I -c "import json,sys; print(json.load(sys.stdin)['$2'])"; }
SPLIT=$(get "$PINS_A" approved_split_manifest_sha256); RECS=$(get "$PINS_A" approved_annotation_manifest_sha256)
[ "$SPLIT" = "$(get "$PINS_B" approved_split_manifest_sha256)" ] && [ "$RECS" = "$(get "$PINS_B" approved_annotation_manifest_sha256)" ] || { echo "pins differ"; exit 5; }
/usr/bin/python3 -I -B $T/_tools/gate_public.py open "$STEPS" "$SPLIT" "$RECS" "$LA+$LB" || exit 4
echo "start: $(date '+%H:%M:%S')"
.venv/bin/python -B -m software.public_data.train_public --task "$TA" --data "public:$BUILT" --max-steps "$STEPS" --out "$T/runs/$LA" $RA > "$T/runs/$LA.log" 2>&1 &
PA=$!
.venv/bin/python -B -m software.public_data.train_public --task "$TB" --data "public:$BUILT" --max-steps "$STEPS" --out "$T/runs/$LB" $RB > "$T/runs/$LB.log" 2>&1 &
PB=$!
wait $PA; RCA=$?; wait $PB; RCB=$?
echo "finish: $(date '+%H:%M:%S') rcA=$RCA rcB=$RCB"
