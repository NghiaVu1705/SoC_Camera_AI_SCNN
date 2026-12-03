#!/bin/bash
# Opening 1 (public_all_v1): plate_r2 + ocr_ccpd_r1 + coarse_r2, after coarse_r1 has finished and the gate is closed.
T=/Users/m1/Documents/EITS-train-public-20261101
while ! grep -q "^finish:" $T/runs/coarse_r1.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next
.venv/bin/python -B - <<'PY'
import torch
from pathlib import Path
from software.training.checkpoint import load_checkpoint
ck = sorted(Path("/Users/m1/Documents/EITS-train-public-20261101/runs/coarse_r1/checkpoints").glob("step_*.pt"))[-1]
torch.save(load_checkpoint(ck)["model_state"], "/Users/m1/Documents/EITS-train-public-20261101/runs/coarse_r1/last_model_state_DEV_ONLY.pt")
print("coarse_r1 last state from", ck.name)
PY
exec caffeinate -i $T/_tools/run_gate.sh 60000 \
 "plate_r2|plate_roi128x192|--data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v1 --init $T/runs/plate_r1/best_model_state_DEV_ONLY.pt --lr 3e-4 --warmup 100 --dev-limit 256 --negative-ratio 16 --device mps" \
 "ocr_ccpd_r1|ocr_line32x160|--data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v1 --init /Users/m1/Documents/EyeInTheSky_Next/data/curated/scnn_training_v1/work/dataset_completion002/infra_evidence/fit_run_20261028/ocr_lr1e-3/ocr_line32x160/best_model_state_DEV_ONLY.pt --lr 5e-4 --warmup 200 --dev-limit 256 --device mps" \
 "coarse_r2|perception_coarse|--data public:/Users/m1/Documents/EITS-public-datasets/_built/public_all_v1 --init $T/runs/coarse_r1/last_model_state_DEV_ONLY.pt --cache-dir /Users/m1/Documents/EITS-public-datasets/_cache/coarse_v1 --lr 5e-4 --warmup 200 --dev-limit 64 --sequence-frames 1 --negative-ratio 32 --regression-weight 0.05 --device mps"
