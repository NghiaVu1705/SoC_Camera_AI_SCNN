#!/bin/bash
# Opening E (rc3 + public_all_v5 = v4 + extra helmet head crops from shravya11/bike-helmet-dataset and
# DeBoniz/helmet-detection-dataset, groups near any alirahman08 image dropped; HF helmet records and roles unchanged):
#  helmet_r4  from helmet_r2 best, with the extra crops (no_helmet train crops 665 -> about 4,900), MPS;
#  ocr_v4b    continuation of ocr_v4a (last) at lr 1.5e-4, same data options, CPU (4 threads).
T=/Users/m1/Documents/EITS-train-public-20261101
until grep -q "^finish:" $T/runs/openingD.log; do sleep 10; done
until /usr/bin/python3 -I -B $T/_tools/gate_public.py state >/dev/null && [ ! -d $T/_tools/gate.lock ]; do sleep 5; done
cd /Users/m1/Documents/EyeInTheSky_Next
.venv/bin/python -B - <<'PY'
import torch
from pathlib import Path
from software.training.checkpoint import load_checkpoint
for run in ("coarse_r7b", "coarse_cap2b", "ocr_v4a"):
    d = Path("/Users/m1/Documents/EITS-train-public-20261101/runs") / run
    ck = sorted((d / "checkpoints").glob("step_*.pt"))[-1]
    out = d / "last_model_state_DEV_ONLY.pt"
    if not out.exists():
        torch.save(load_checkpoint(ck)["model_state"], out)
    print(run, "last state from", ck.name)
PY
V5=/Users/m1/Documents/EITS-public-datasets/_built/public_all_v5
exec caffeinate -i $T/_tools/run_gate.sh 200000 \
 "helmet_r4|helmet_roi96|--data rc3 --data public:$V5 --init $T/runs/helmet_r2/best_model_state_DEV_ONLY.pt --lr 2e-4 --warmup 100 --dev-limit 128 --device mps" \
 "ocr_v4b|ocr_line32x160|--data rc3 --data public:$V5 --no-rc3-rows --init $T/runs/ocr_v4a/last_model_state_DEV_ONLY.pt --dataset-repeat ccpd_green=3 --ocr-char-repeat F=3 --ocr-corner-jitter 0.06 --lr 1.5e-4 --warmup 50 --dev-limit 64 --device cpu --threads 4"
