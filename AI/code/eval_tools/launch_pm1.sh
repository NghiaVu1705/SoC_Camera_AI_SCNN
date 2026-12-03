#!/bin/bash
# Openings P1..P7 (05/11/2026). Owner's reply in chat: "Train both A90 and A95", given after the session listed the acts:
# register both graphs as an additive dev registry (configs/dev/scnn_graphs_coarse_pm1.json), fix TASKS Q9 with a
# per-run --data-order-seed, open the gate with run_gate.sh for chains of 1,800 s runs and restore it after each run,
# evaluate dev/test as for v2 and rider/head separately, update the reports. Plan written before any result:
# coarse_pm1_20261105/PLAN_TRAIN_A90_A95_20261105.md.
#
# perception_coarse_dev_a90 and perception_coarse_dev_a95 train side by side (one opening, two runs sharing the GPU, same
# data pins; two v2 runs shared the GPU on 03/11 at 10.3-10.7k steps each against 11.0k for v2 alone), each from its own
# init (INIT_SEED, residual branches near identity), with the v2 chain's recipe (rc3 adapter for the pins, no rc3 rows,
# central cells radius 1, over-cap objects ignored, negative ratio 16, regression weight 0.1, batch 1, sequence 1,
# in-loop DEV pass of 8 items): 4 x lr 3e-4, 2 x 1e-4, 1 x 3e-5, chained with --init <previous last state>.
# Q9: stage k trains with --data-order-seed 1732+k (m1 = 1733, the pilot default), the same seed for both graphs.
# After each opening both last states get the dev600 monitor on the CPU (eval_dev600_pm1.sh, in the background).
set -u
T=/Users/m1/Documents/EITS-train-public-20261101
V3=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v3
C=/Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next || exit 9
COMMON="--data rc3 --data public:$V3 --no-rc3-rows --cache-dir $C --coarse-positive-cells central --coarse-central-radius 1 --coarse-max-box vehicle=256,rider=224,head=96 --warmup 50 --dev-limit 8 --sequence-frames 1 --negative-ratio 16 --regression-weight 0.1 --device mps"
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
P90=""; P95=""; k=0
for stage in "m1:3e-4" "m2:3e-4" "m3:3e-4" "m4:3e-4" "m5:1e-4" "m6:1e-4" "m7:3e-5"; do
  k=$((k + 1)); S=${stage%%:*}; LR=${stage#*:}; SEED=$((1732 + k))
  L90=coarse_a90_$S; L95=coarse_a95_$S
  I90=${P90:+--init $P90}; I95=${P95:+--init $P95}
  echo "opening $S (lr $LR, data order seed $SEED): $(date '+%H:%M:%S')"
  $T/_tools/run_gate.sh 200000 \
    "$L90|perception_coarse|--graph perception_coarse_dev_a90 $COMMON $I90 --lr $LR --data-order-seed $SEED" \
    "$L95|perception_coarse|--graph perception_coarse_dev_a95 $COMMON $I95 --lr $LR --data-order-seed $SEED" \
    > $T/runs/opening_pm1_$S.log 2>&1
  RC=$?; echo "opening $S rc=$RC $(date '+%H:%M:%S')"; [ $RC = 0 ] || exit 1
  last_state $L90 || exit 2
  last_state $L95 || exit 2
  P90=$T/runs/$L90/last_model_state_DEV_ONLY.pt; P95=$T/runs/$L95/last_model_state_DEV_ONLY.pt
  ( $T/_tools/eval_dev600_pm1.sh $P90 ${L90}_last perception_coarse_dev_a90 > $T/runs/$L90.dev600.txt 2>&1 & )
  ( $T/_tools/eval_dev600_pm1.sh $P95 ${L95}_last perception_coarse_dev_a95 > $T/runs/$L95.dev600.txt 2>&1 & )
done
/usr/bin/python3 -I -B $T/_tools/gate_public.py state || exit 5
echo "chain done: $(date '+%H:%M:%S')"
