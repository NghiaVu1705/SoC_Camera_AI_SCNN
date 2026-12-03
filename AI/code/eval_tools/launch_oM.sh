#!/bin/bash
# Openings M1..M7 (04/11/2026, Direction A, owner's request "Train v2 toàn bộ dữ liệu"; terms of DECISION_RECORD_20261103):
# perception_coarse_dev_v2 on the whole public_all_v3 train role with the v1 chain's recipe (rc3 adapter for the pins, no
# rc3 rows, central cells radius 1, over-cap objects ignored, negative ratio 16, regression weight 0.1, batch 1,
# sequence 1, in-loop DEV pass of 8 items). Warm start: the own-init chain of the 512-image probe (coarse_v2s_b last;
# its 512 images belong to the same train role). One run at a time on the GPU, 1,800 s each (pilot cap), annealing by
# chaining runs: 4 x lr 3e-4, 2 x 1e-4, 1 x 3e-5. After each run its last state gets the dev600 monitor on the CPU
# (eval_dev600_v2.sh, in the background). Each opening restores the closed config itself (run_gate.sh).
set -u
T=/Users/m1/Documents/EITS-train-public-20261101
V3=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v3
C=/Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next || exit 9
COMMON="--graph perception_coarse_dev_v2 --data rc3 --data public:$V3 --no-rc3-rows --cache-dir $C --coarse-positive-cells central --coarse-central-radius 1 --coarse-max-box vehicle=256,rider=224,head=96 --warmup 50 --dev-limit 8 --sequence-frames 1 --negative-ratio 16 --regression-weight 0.1 --device mps"
last_state() {
  .venv/bin/python -B - "$1" <<'PY'
import sys, torch
from pathlib import Path
from software.training.checkpoint import load_checkpoint
d = Path("/Users/m1/Documents/EITS-train-public-20261101/runs") / sys.argv[1]
ck = sorted((d / "checkpoints").glob("step_*.pt"))[-1]
out = d / "last_model_state_DEV_ONLY.pt"
if not out.exists():
    torch.save(load_checkpoint(ck)["model_state"], out)
print(sys.argv[1], "last state from", ck.name, flush=True)
PY
}
PREV=$T/runs/coarse_v2s_b/last_model_state_DEV_ONLY.pt
for stage in "m1:3e-4" "m2:3e-4" "m3:3e-4" "m4:3e-4" "m5:1e-4" "m6:1e-4" "m7:3e-5"; do
  S=${stage%%:*}; LR=${stage#*:}; L=coarse_v2f_$S
  echo "opening $S (lr $LR): $(date '+%H:%M:%S')"
  $T/_tools/run_gate.sh 200000 "$L|perception_coarse|$COMMON --init $PREV --lr $LR" > $T/runs/opening_v2f_$S.log 2>&1
  RC=$?; echo "opening $S rc=$RC $(date '+%H:%M:%S')"; [ $RC = 0 ] || exit 1
  last_state $L || exit 2
  PREV=$T/runs/$L/last_model_state_DEV_ONLY.pt
  ( $T/_tools/eval_dev600_v2.sh $PREV ${L}_last > $T/runs/$L.dev600.txt 2>&1 & )
done
/usr/bin/python3 -I -B $T/_tools/gate_public.py state || exit 5
echo "chain done: $(date '+%H:%M:%S')"
