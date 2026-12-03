#!/bin/bash
# One public-round training run: print pins, open the gate bound to them, train, always restore the config.
# usage: run_public.sh <label> <task> <max_steps> <train_public args...>
set -u
REPO=/Users/m1/Documents/EyeInTheSky_Next
T=/Users/m1/Documents/EITS-train-public-20261101
LABEL=$1; TASK=$2; STEPS=$3; shift 3
cd "$REPO" || exit 9
restore() { git -C "$REPO" checkout -- configs/model_training.json; /usr/bin/python3 -I -B $T/_tools/gate_public.py state; }
trap restore EXIT
PINS=$(.venv/bin/python -B -m software.public_data.train_public --task "$TASK" "$@" --print-pins) || exit 3
SPLIT=$(echo "$PINS" | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)["approved_split_manifest_sha256"])')
RECS=$(echo "$PINS" | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)["approved_annotation_manifest_sha256"])')
echo "pins: $PINS"
/usr/bin/python3 -I -B $T/_tools/gate_public.py open "$STEPS" "$SPLIT" "$RECS" "$LABEL" || exit 4
echo "start: $(date '+%H:%M:%S')"
.venv/bin/python -B -m software.public_data.train_public --task "$TASK" --max-steps "$STEPS" --out "$T/runs/$LABEL" "$@"
RC=$?
echo "finish: $(date '+%H:%M:%S') rc=$RC"
exit $RC
