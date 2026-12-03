#!/bin/bash
# Openings K and L (03/11/2026, Direction A feasibility probe, DECISION_RECORD_20261103.md): perception_coarse_dev_v2 on
# the same 512 train images and the same budget as the v1 probe (coarse_cap2a then coarse_cap2b: coarse_r5 init, one
# 1,800 s run at lr 3e-4 then one at 5e-5, each sharing the GPU with another coarse run; 13,308 + 13,436 steps). The
# pilot contract caps every run at 1,800 s (a first attempt with --max-seconds 7200 was refused before any step):
#  coarse_v2p_a  v2 warm-started with --init-partial from coarse_r5 last (tensors whose name and shape match), lr 3e-4;
#  coarse_v2s_a  v2 from its own init (residual branches near identity), lr 3e-4;
# then the anneal of each at lr 5e-5 (coarse_v2p_b, coarse_v2s_b, opening L) and the fit measurement on the same 512
# images (eval_fit512_v2.sh). Each opening restores the closed config itself (run_gate.sh). Weights are dev-only.
set -u
T=/Users/m1/Documents/EITS-train-public-20261101
V3=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v3
C=/Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next || exit 9
COMMON="--graph perception_coarse_dev_v2 --data rc3 --data public:$V3 --no-rc3-rows --cache-dir $C --coarse-positive-cells central --coarse-central-radius 1 --coarse-max-box vehicle=256,rider=224,head=96 --warmup 50 --dev-limit 8 --sequence-frames 1 --negative-ratio 16 --regression-weight 0.1 --device mps --train-limit 512"
last_states() {
  .venv/bin/python -B - "$@" <<'PY'
import sys, torch
from pathlib import Path
from software.training.checkpoint import load_checkpoint
for run in sys.argv[1:]:
    d = Path("/Users/m1/Documents/EITS-train-public-20261101/runs") / run
    ck = sorted((d / "checkpoints").glob("step_*.pt"))[-1]
    out = d / "last_model_state_DEV_ONLY.pt"
    if not out.exists():
        torch.save(load_checkpoint(ck)["model_state"], out)
    print(run, "last state from", ck.name, flush=True)
PY
}
echo "opening K: $(date '+%H:%M:%S')"
$T/_tools/run_gate.sh 200000 \
 "coarse_v2p_a|perception_coarse|$COMMON --init-partial $T/runs/coarse_r5/last_model_state_DEV_ONLY.pt --lr 3e-4" \
 "coarse_v2s_a|perception_coarse|$COMMON --lr 3e-4" > $T/runs/openingK.log 2>&1
RC=$?; echo "opening K rc=$RC $(date '+%H:%M:%S')"; [ $RC = 0 ] || exit 1
last_states coarse_v2p_a coarse_v2s_a || exit 2
echo "opening L: $(date '+%H:%M:%S')"
$T/_tools/run_gate.sh 200000 \
 "coarse_v2p_b|perception_coarse|$COMMON --init $T/runs/coarse_v2p_a/last_model_state_DEV_ONLY.pt --lr 5e-5" \
 "coarse_v2s_b|perception_coarse|$COMMON --init $T/runs/coarse_v2s_a/last_model_state_DEV_ONLY.pt --lr 5e-5" > $T/runs/openingL.log 2>&1
RC=$?; echo "opening L rc=$RC $(date '+%H:%M:%S')"; [ $RC = 0 ] || exit 3
last_states coarse_v2p_b coarse_v2s_b || exit 4
/usr/bin/python3 -I -B $T/_tools/gate_public.py state || exit 5
for run in coarse_v2p_a coarse_v2s_a coarse_v2p_b coarse_v2s_b; do
  echo "fit512 $run: $($T/_tools/eval_fit512_v2.sh $T/runs/$run/last_model_state_DEV_ONLY.pt ${run}_last)"
done
echo "done: $(date '+%H:%M:%S')"
