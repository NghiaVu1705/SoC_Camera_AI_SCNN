#!/bin/bash
# Opening B decision: last states of coarse_r6a/r6b, then the suite on best and last of both (two chains in parallel).
T=/Users/m1/Documents/EITS-train-public-20261101
cd /Users/m1/Documents/EyeInTheSky_Next || exit 9
.venv/bin/python -B - <<'PY'
import torch
from pathlib import Path
from software.training.checkpoint import load_checkpoint
for run in ("coarse_r6a", "coarse_r6b"):
    d = Path("/Users/m1/Documents/EITS-train-public-20261101/runs") / run
    ck = sorted((d / "checkpoints").glob("step_*.pt"))[-1]
    out = d / "last_model_state_DEV_ONLY.pt"
    if not out.exists():
        torch.save(load_checkpoint(ck)["model_state"], out)
    print(run, "last state from", ck.name)
PY
( $T/_tools/eval_coarse.sh $T/runs/coarse_r6a/last_model_state_DEV_ONLY.pt r6a_last mps
  $T/_tools/eval_coarse.sh $T/runs/coarse_r6a/best_model_state_DEV_ONLY.pt r6a_best mps ) &
( $T/_tools/eval_coarse.sh $T/runs/coarse_r6b/last_model_state_DEV_ONLY.pt r6b_last mps
  $T/_tools/eval_coarse.sh $T/runs/coarse_r6b/best_model_state_DEV_ONLY.pt r6b_best mps ) &
wait
echo done
